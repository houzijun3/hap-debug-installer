//! Auditable in-process HDC TCP host transport for Qingqi.
//!
//! Adapted from Muka Rust HDC (MIT). The application starts an HDC host
//! server on a private loopback port and keeps the RSA host key in its own
//! sandbox. No executable is extracted or launched from a writable directory.

mod auth;
mod client;
mod net_discover;
pub mod local_discover;
mod local_diag;
mod local_tcp;
mod lan_neighbors;
pub use local_discover::discover_local_port;
mod parser;
mod server;
mod transfer;
mod usb;

#[cfg(target_os = "windows")]
mod usb_hotplug_windows;

use std::io::{self, Error, ErrorKind};
use std::path::Path;
use std::sync::Mutex;
use std::time::{Duration, Instant};

struct Host {
    port: u16,
    connections: server::ConnectMap,
    tcp: server::TcpMap,
    stop: tokio::sync::oneshot::Sender<()>,
    thread: std::thread::JoinHandle<()>,
}

// Start and stop are serialized. The host thread never takes this lock.
static HOST: Mutex<Option<Host>> = Mutex::new(None);

// Read-only UI observations never issue another HDC command or wait for the
// install queue. Bytes count successful host transport writes, not bm work.
static INSTALL_PROGRESS: Mutex<Option<std::collections::HashMap<String, (&'static str, u64, u64, Instant)>>> = Mutex::new(None);
fn set_install_progress(path: &str, phase: &'static str, sent: u64, total: u64) {
    if let Ok(mut rows) = INSTALL_PROGRESS.lock() {
        let rows=rows.get_or_insert_with(std::collections::HashMap::new);
        if !rows.contains_key(path) && rows.len() >= 128 {
            if let Some(old)=rows.iter().min_by_key(|(_,row)|row.3).map(|(key,_)|key.clone()) { rows.remove(&old); }
        }
        rows.insert(path.into(),(phase,sent.min(total),total,Instant::now()));
    }
}
pub fn reset_install_progress(path: &str) { set_install_progress(path,"waiting",0,0); }
pub fn report_install_progress(path: &str, phase: &'static str, sent: u64, total: u64) { set_install_progress(path,phase,sent,total); }
pub fn report_observed_file_progress(path: &str, sent: u64, total: u64) {
    if let Ok(mut rows)=INSTALL_PROGRESS.lock() {
        if let Some(row)=rows.as_mut().and_then(|rows|rows.get_mut(path)) { *row=("transfer",sent.min(total),total,Instant::now()); }
    }
}
pub fn install_progress(path: &str) -> (&'static str,u64,u64) {
    INSTALL_PROGRESS.lock().ok().and_then(|rows|rows.as_ref().and_then(|rows|rows.get(path).map(|row|(row.0,row.1,row.2)))).unwrap_or(("waiting",0,0))
}

#[cfg(test)]
mod progress_tests {
    #[test]
    fn parallel_install_observations_are_independent() {
        let a="/sandbox/parallel-a.hap";let b="/sandbox/parallel-b.hap";
        super::reset_install_progress(a);super::reset_install_progress(b);
        super::report_install_progress(a,"transfer",50,100);
        super::report_install_progress(b,"transfer",150,200);
        assert_eq!(super::install_progress(a),("transfer",50,100));
        assert_eq!(super::install_progress(b),("transfer",150,200));
        super::report_observed_file_progress(a,60,100);
        assert_eq!(super::install_progress(b),("transfer",150,200));
    }
    #[test]
    fn transfer_observation_is_bound_to_its_file_and_does_not_invent_bm_percent() {
        super::reset_install_progress("/sandbox/one.hap");
        assert_eq!(super::install_progress("/sandbox/one.hap"), ("waiting", 0, 0));
        super::report_install_progress("/sandbox/one.hap", "transfer", 40, 100);
        assert_eq!(super::install_progress("/sandbox/one.hap"), ("transfer", 40, 100));
        assert_eq!(super::install_progress("/sandbox/other.hap"), ("waiting", 0, 0));
        super::report_observed_file_progress("/sandbox/other.hap", 99, 100);
        assert_eq!(super::install_progress("/sandbox/one.hap"), ("transfer", 40, 100));
        super::report_observed_file_progress("/sandbox/one.hap", 50, 100);
        assert_eq!(super::install_progress("/sandbox/one.hap"), ("transfer", 50, 100));
        super::report_install_progress("/sandbox/one.hap", "installing", 110, 100);
        assert_eq!(super::install_progress("/sandbox/one.hap"), ("installing", 100, 100));
    }
}

fn host() -> io::Result<std::sync::MutexGuard<'static, Option<Host>>> {
    HOST.lock().map_err(|_| Error::other("HDC host lock poisoned"))
}

/// Keep ownership of the socket from bind to shutdown. Never probe or adopt another listener.
pub fn start(key_root: &Path, port: u16) -> io::Result<u16> {
    if port < 1024 || !key_root.is_absolute() {
        return Err(Error::new(ErrorKind::InvalidInput, "invalid HDC port or key root"));
    }
    let mut slot = host()?;
    auth::set_key_root(key_root.to_path_buf())?;
    if let Some(current) = slot.as_ref() {
        if !current.thread.is_finished() {
            return Ok(current.port);
        }
    }
    if let Some(stale) = slot.take() {
        let _ = stale.thread.join();
    }

    let listener = std::net::TcpListener::bind(("127.0.0.1", port))
        .or_else(|_| std::net::TcpListener::bind(("127.0.0.1", 0)))?;
    let actual = listener.local_addr()?.port();
    listener.set_nonblocking(true)?;
    let connections = server::ConnectMap::new();
    let tcp = server::TcpMap::new();
    let maps = (connections.clone(), tcp.clone());
    let (stop, stopped) = tokio::sync::oneshot::channel();
    let (ready, started) = std::sync::mpsc::channel();
    let thread = std::thread::Builder::new().name("qingqi-hdc-server".into()).spawn(move || {
        let runtime = match tokio::runtime::Builder::new_multi_thread().enable_all().worker_threads(2).build() {
            Ok(runtime) => runtime,
            Err(error) => { let _ = ready.send(Err(error)); return; }
        };
        runtime.block_on(async move {
            let listener = match tokio::net::TcpListener::from_std(listener) {
                Ok(listener) => listener,
                Err(error) => { let _ = ready.send(Err(error)); return; }
            };
            if ready.send(Ok(())).is_err() { return; }
            tokio::select! {
                biased;
                _ = stopped => {}
                result = server::run_embedded_server_mode(listener, maps.0, maps.1) => {
                    if let Err(error) = result {
                        tracing::error!("HDC server stopped: {error}");
                    }
                }
            }
        });
        // Dropping this dedicated runtime cancels its sockets, session readers and heartbeats.
    })?;
    match started.recv_timeout(Duration::from_secs(5)) {
        Ok(Ok(())) => {
            *slot = Some(Host { port: actual, connections, tcp, stop, thread });
            Ok(actual)
        }
        failure => {
            let _ = stop.send(());
            let _ = thread.join();
            Err(match failure {
                Ok(Err(error)) => error,
                Err(std::sync::mpsc::RecvTimeoutError::Timeout) =>
                    Error::new(ErrorKind::TimedOut, "HDC host startup timed out"),
                _ => Error::other("HDC host failed to start"),
            })
        }
    }
}

/// Called on the native async command queue, never on the UI thread.
pub fn shutdown() -> io::Result<()> {
    let mut slot = host()?;
    if let Some(active) = slot.take() {
        let _ = active.stop.send(());
        active.thread.join().map_err(|_| Error::other("HDC host thread panicked"))?;
    }
    Ok(())
}

/// Drop every device link, releasing the device's debug endpoint.
///
/// Used when we are done (and by the manual "disconnect" control), so other
/// tools can reach the device. The server keeps listening; the next command
/// reconnects on its own.
pub fn disconnect() -> io::Result<usize> {
    disconnect_matching(None)
}

/// Reconnecting loopback must leave independently selected LAN peers intact.
pub fn disconnect_target(target: &str) -> io::Result<usize> {
    disconnect_matching(Some(target))
}

fn disconnect_matching(target: Option<&str>) -> io::Result<usize> {
    let slot = host()?;
    let Some(Host { connections: connect_map, tcp: tcp_map, .. }) = slot.as_ref() else {
        return Ok(0);
    };
    let keys = {
        let runtime = tokio::runtime::Builder::new_current_thread().enable_all().build()?;
        runtime.block_on(connect_map.keys()).into_iter()
            .filter(|key| target.map(|value| key == value).unwrap_or(true)).collect::<Vec<_>>()
    };
    if keys.is_empty() {
        return Ok(0);
    }
    let dropped = keys.len();
    let runtime = tokio::runtime::Builder::new_current_thread().enable_all().build()?;
    runtime.block_on(async {
        for key in keys {
            if let Some(session_id) = connect_map.get_session_id(&key).await {
                tcp_map.end_session(session_id).await;
                connect_map.remove_session(&key,session_id).await;
            }
        }
    });
    Ok(dropped)
}

pub fn command(port: u16, arguments: &[String], timeout: Duration) -> io::Result<String> {
    if arguments.is_empty() {
        return Err(Error::new(ErrorKind::InvalidInput, "empty HDC command"));
    }
    let address = format!("127.0.0.1:{port}");
    let mut argv = vec!["hdc".to_string(), "-p".to_string(),
        "-s".to_string(), address];
    argv.extend(arguments.iter().cloned());
    let parsed = parser::parse_command(argv.into_iter())?;
    let runtime = tokio::runtime::Builder::new_current_thread().enable_all().build()?;
    runtime.block_on(async {
        tokio::time::timeout(timeout, async {
            let mut client = client::Client::new(&parsed).await?;
            client.handshake().await?;
            client.execute_command().await?;
            Ok(client.take_output())
        }).await.map_err(|_| Error::new(ErrorKind::TimedOut, "HDC command timed out"))?
    })
}

#[test]
fn embedded_host_restarts_without_usb_or_lingering_listeners() -> io::Result<()> {
    use std::io::Read;
    use std::net::{TcpListener, TcpStream};
    let root = std::env::temp_dir();
    let occupied = TcpListener::bind(("127.0.0.1", 0))?;
    let requested = occupied.local_addr()?.port();
    let timeout = Duration::from_secs(3);
    shutdown()?;
    let starters: Vec<_> = (0..8).map(|_| {
        std::thread::spawn(move || start(&std::env::temp_dir(), requested))
    }).collect();
    let port = start(&root, requested)?;
    assert_ne!(port, requested);
    for starter in starters {
        assert_eq!(starter.join().unwrap()?, port);
    }
    let mut socket = TcpStream::connect(("127.0.0.1", port))?;
    socket.set_read_timeout(Some(timeout))?;
    let mut buf = [0; 512];
    assert!(socket.read(&mut buf)? > 0);
    shutdown()?;
    loop {
        match socket.read(&mut buf) {
            Ok(0) => break,
            Ok(_) => continue,
            Err(e) if e.kind() == ErrorKind::ConnectionReset => break,
            Err(e) => return Err(e),
        }
    }
    for _ in 0..100 {
        let port = start(&root, requested)?;
        assert_ne!(port, requested);
        command(port, &["list".into(), "targets".into()], timeout)?;
        shutdown()?;
        shutdown()?;
        let _released = TcpListener::bind(("127.0.0.1", port))?;
    }
    assert_eq!(server::USB_MONITORS.load(std::sync::atomic::Ordering::SeqCst), 0);
    Ok(())
}

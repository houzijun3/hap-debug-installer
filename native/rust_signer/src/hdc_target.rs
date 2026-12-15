use std::sync::Mutex;

pub static COMMAND_LOCK: Mutex<()> = Mutex::new(());
static LOCAL_TARGET: Mutex<Option<String>> = Mutex::new(None);

pub fn remember_local(target: &str) {
    if let Ok(mut row) = LOCAL_TARGET.lock() {
        *row = Some(target.into());
    }
}

pub fn local() -> Option<String> {
    LOCAL_TARGET.lock().ok().and_then(|row| row.clone())
}

pub fn arguments(args: &[String]) -> Vec<String> {
    if matches!(args.first().map(String::as_str), Some("tconn" | "list")) {
        return args.to_vec();
    }
    let mut scoped = vec!["-t".into(), local().unwrap_or_else(|| "127.0.0.1:0".into())];
    scoped.extend_from_slice(args);
    scoped
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn pin_only_the_local_device_and_never_select_a_default_peer() {
        let args = vec!["shell".into()];
        assert_eq!(arguments(&args)[1], "127.0.0.1:0");
        remember_local("127.0.0.1:55123");
        assert_eq!(arguments(&args), ["-t", "127.0.0.1:55123", "shell"]);
    }
}

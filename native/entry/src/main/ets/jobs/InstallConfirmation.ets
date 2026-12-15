export class InstallConfirmation {
  private static requests: string[] = [];
  private static presenting: string = '';
  private static presenter: number = -1;
  private static lease: number = 0;
  private static revisions:Map<string,number>=new Map();
  private static claimedRevision:number=0;
  private static owner: number = -1;
  private static nextId: number = 0;
  private static listeners: Map<number, (jobId: string) => void> = new Map();

  static subscribe(listener: (jobId: string) => void): number {
    const id = ++InstallConfirmation.nextId;
    InstallConfirmation.listeners.set(id, listener);
    return id;
  }

  private static notify(id: number, jobId: string): void {
    try { InstallConfirmation.listeners.get(id)?.(jobId); } catch (_) {}
  }

  static activate(id: number): void {
    if (InstallConfirmation.owner !== id) InstallConfirmation.notify(InstallConfirmation.owner, '');
    InstallConfirmation.owner = id;
    InstallConfirmation.pump();
  }

  static isOwner(id: number): boolean {
    return id > 0 && InstallConfirmation.owner === id && InstallConfirmation.listeners.has(id);
  }

  static isRequested(id: string): boolean { return InstallConfirmation.requests.includes(id); }

  static deactivate(id: number): void {
    if (InstallConfirmation.owner !== id) return;
    InstallConfirmation.notify(id, '');
    InstallConfirmation.owner = -1;
  }

  static unsubscribe(id: number): void {
    InstallConfirmation.deactivate(id);
    InstallConfirmation.listeners.delete(id);
  }

  private static pump():void{
    if(InstallConfirmation.presenting||InstallConfirmation.owner<0)return;
    InstallConfirmation.notify(InstallConfirmation.owner,InstallConfirmation.requests[0]??'');
  }
  static claim(owner:number,id:string):number{
    if(!InstallConfirmation.isOwner(owner)||InstallConfirmation.presenting||InstallConfirmation.requests[0]!==id)return 0;
    InstallConfirmation.presenting=id;InstallConfirmation.presenter=owner;
    InstallConfirmation.claimedRevision=InstallConfirmation.revisions.get(id)??0;
    return ++InstallConfirmation.lease;
  }
  static valid(owner:number,id:string,lease:number):boolean{
    return InstallConfirmation.isOwner(owner)&&InstallConfirmation.presenter===owner&&
      InstallConfirmation.presenting===id&&InstallConfirmation.lease===lease&&InstallConfirmation.requests.includes(id)&&
      InstallConfirmation.claimedRevision===(InstallConfirmation.revisions.get(id)??0);
  }
  static finish(owner:number,id:string,lease:number,requeue:boolean=false):void{
    if(InstallConfirmation.presenter!==owner||InstallConfirmation.presenting!==id||InstallConfirmation.lease!==lease)return;
    InstallConfirmation.presenting='';InstallConfirmation.presenter=-1;
    if(!requeue&&InstallConfirmation.claimedRevision===(InstallConfirmation.revisions.get(id)??0)){
      InstallConfirmation.requests=InstallConfirmation.requests.filter((key)=>key!==id);
    }
    if(!InstallConfirmation.requests.includes(id))InstallConfirmation.revisions.delete(id);
    InstallConfirmation.pump();
  }
  static request(jobId: string): void {
    if(!jobId)return;
    if(!InstallConfirmation.requests.includes(jobId)){
      InstallConfirmation.requests.push(jobId);
      InstallConfirmation.revisions.set(jobId,(InstallConfirmation.revisions.get(jobId)??0)+1);
    }
    InstallConfirmation.pump();
  }
  static clear(jobId: string): void {
    InstallConfirmation.requests=InstallConfirmation.requests.filter((id)=>id!==jobId);
    // A native dialog still visible owns its lease until its promise settles.
    // Cancellation must not allow the next target to open underneath it.
    InstallConfirmation.pump();
  }
}

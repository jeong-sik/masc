"""Inspect the received files and repeat the same programme through a loopback listener."""
import collections,json,os,subprocess,socket,sys,time
from pathlib import Path
source, dest=map(Path,sys.argv[1:3])
dest.mkdir(parents=True,exist_ok=True)
chromium=source/"chromium"
master=chromium/"recording"/"tv.mp4"
def packets(path):
    result=json.loads(subprocess.check_output(["ffprobe","-v","error","-threads","1",
       "-show_packets","-show_data_hash","sha256","-show_entries","packet=codec_type,pts_time,size,flags,data_hash","-of","json",str(path)]))
    return {key:[p for p in result["packets"] if p["codec_type"]==key] for key in ("video","audio")}
reference=packets(master)
def summary(path):
    read=packets(path)
    info={}
    for key,recv in read.items():
        expected=reference[key]
        equal=[i for i,(a,b) in enumerate(zip(expected,recv)) if a["data_hash"]==b["data_hash"]]
        nxt=expected[len(recv)] if len(recv)<len(expected) else None
        info[key]=dict(n=len(recv),same_hash_at_index=len(equal),first=recv[0],last=recv[-1],next_reference=nxt)
    return info
def save():
    (dest/"rtmp.json").write_text(json.dumps(results,indent=2)+"\n")
results=dict(source=os.environ["SOURCE"],recording_run=os.environ["AIR_RUN"],
    input={k:summary(p) for k,p in (("reference",master),("rtmp",chromium/"rtmp.mp4"),("srt",chromium/"srt.mp4"))},
    trials=[])
print("Input",results["input"],flush=True)
save()
def trial(name,rate,args):
    with socket.socket(type=socket.SOCK_STREAM) as s:
        s.bind(("127.0.0.1",0))
        url=f"rtmp://127.0.0.1:{s.getsockname()[1]}/live/main"
    received=dest/"received.mp4"
    command=["ffmpeg","-nostdin","-v","error","-y","-threads","1"]
    listener=subprocess.Popen([*command,"-listen","1","-timeout","8","-i",url,
        "-map","0:v:0","-map","0:a:0","-c","copy","-movflags","+faststart",str(received)],stderr=subprocess.PIPE)
    try:
        time.sleep(.35)
        then=time.monotonic()
        flags="no_duration_filesize"+("+no_sequence_end" if name=="noend" else "")
        sender=subprocess.run([*command,"-progress","pipe:1","-nostats","-xerror","-readrate",str(rate),"-i",str(master),
            "-t","16","-map","0:v:0","-map","0:a:0","-c","copy","-f","flv","-flvflags",flags,*args,url],
            capture_output=True,text=True,timeout=35)
        _,err=listener.communicate(timeout=12)
        info=dict(name=name,rate=rate,args=args,flags=flags,elapsed=round(time.monotonic()-then,3),
           sender=sender.returncode,receiver=listener.returncode,sender_log=sender.stderr[-500:],receiver_log=err.decode()[-500:],
           tail=sender.stdout.strip().splitlines()[-10:])
        if received.exists():
            info.update(summary(received))
            received.unlink()
        results["trials"].append(info)
        save()
        print(name,rate,info["elapsed"],[(k,info.get(k,{}).get("n"),info.get(k,{}).get("same_hash_at_index")) for k in ("video","audio")],flush=True)
        assert not sender.returncode and not listener.returncode,info
    finally:
        if listener.poll() is None:
            listener.kill()
            listener.wait()
variants={"base":[],"flush":["-flush_packets","1"],"nodelay":["-tcp_nodelay","1"],
          "both":["-flush_packets","1","-tcp_nodelay","1"],"noend":["-flush_packets","1","-tcp_nodelay","1"]}
for i in range(5):
    for key in (list(variants) if i%2==0 else list(reversed(variants))):
        trial(key,24,variants[key])
for key in ("base","both","flush","nodelay","both","base"):
    trial(key,1,variants[key])
print("complete",len(results["trials"]),flush=True)

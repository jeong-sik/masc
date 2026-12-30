"""Two actual listeners on separate loopback transports for the station's third original programme."""
import asyncio,hashlib,json,os,socket,subprocess,sys,time
from pathlib import Path

turns=[
    ("F2", "유진", "start", "사라진 삼 초", "마스크 라디오, 방송실의 두 사람입니다. 지호 씨, 방송하다가 삼 초 동안 아무 소리도 안 나면, 뭘 먼저 하세요?"),
    ("M2", "지호", "rain", "볼륨을 올리기 전에", "전 이어폰부터 만져 봐요. 그러다 갑자기 소리가 커져서 깜짝 놀란 적도 있어요."),
    ("F2", "유진", "booth", "똑같이 조용한 두 파일", "오늘은 볼륨 그대로 두세요. 시험 방송을 녹음했더니, 영상도 라디오도 똑같은 자리에서 소리가 사라졌거든요."),
    ("M2", "지호", "tide", "두 번 듣고도 놓친 것", "잠깐만요. 양쪽 소리가 같은지 확인하는 검사라면, 둘 다 조용해도 통과하겠네요."),
    ("F2", "유진", "booth", "이번 쉼은 약속한 겁니다", "맞아요. 그때 얼마나 길게 느껴졌는지, 우리도 여기서 딱 한 번 쉬어 볼게요. 지금부터요."),
    ("M2", "지호", "rain", "기다리는 사람의 시간", "와, 진짜 길다. 저 지금 유진 씨가 다시 말하기만 기다렸어요. 그런데 그날은 뭐가 문제였어요?"),
    ("F2", "유진", "booth", "여섯 번째 전환", "여섯 번째로 화면 제목을 바꾼 순간이었어요. 소리를 읽는 프로그램에, 어디부터 재생하라고 숫자 하나를 보냈죠."),
    ("M2", "지호", "tide", "아주 작은 수", "그 숫자가 너무 작아서 쓰는 방법이 바뀌었군요. 받는 쪽에서는 그 표기를 읽지 못했고요."),
    ("F2", "유진", "booth", "표기를 바꿔 다시 재생", "네. 소수점 아래 여섯 자리로 적어서 다시 보냈어요. 이번엔 시작 위치를 바꿔 가며 아흔여섯 번, 첫 소리부터 대조해 봤죠."),
    ("M2", "지호", "rain", "첫 소리부터 맞춰 보기", "처음에는 일흔두 번만 맞았는데, 고친 뒤에는 아흔여섯 번 모두 원하는 자리에서 소리가 시작됐어요."),
    ("F2", "유진", "booth", "같은 무음, 다른 기록", "오늘 우리가 쉰 시간도 기록에 남겠죠. 나중에 방송을 다시 들을 때, 그 자리에 어떤 일이 있었는지 같이 볼 수 있어요."),
    ("M2", "지호", "tide", "다시 만나요", "그럼 이제 마음 편하게 이어폰을 내려놓겠습니다. 지금까지 마스크 라디오, 방송실의 두 사람이었습니다."),
]

def write(path,obj):
    path.write_text(json.dumps(obj,ensure_ascii=False,allow_nan=False,indent=2)+"\n")
def read(path):
    return json.loads(path.read_text())
def digest(path):
    with path.open("rb") as f:return hashlib.file_digest(f,"sha256").hexdigest()

async def receive(out,radio,seconds,kind):
    folder=out/kind
    folder.mkdir(mode=0o700)
    srt=kind=="srt"
    while True:
        with socket.socket(type=socket.SOCK_DGRAM if srt else socket.SOCK_STREAM) as bound:
            bound.bind(("127.0.0.1",0))
            port=bound.getsockname()[1]
        if port!=radio:break
    source=["-i",f"srt://127.0.0.1:{port}?mode=listener&latency=200000&listen_timeout=12000000"] if srt else [
        "-listen","1","-timeout","12","-i",f"rtmp://127.0.0.1:{port}/live/main"]
    procs=[]
    try:
        start=time.monotonic()
        listen=await asyncio.create_subprocess_exec("ffmpeg","-nostdin","-v","error","-n",*source,
            "-map","0:v:0","-map","0:a:0","-c","copy","-movflags","+faststart",folder/"received.mp4",
            stderr=asyncio.subprocess.PIPE)
        procs.append(listen)
        await asyncio.sleep(.2)
        send=await asyncio.create_subprocess_exec(sys.executable,"-B","scripts/radio-aircheck.py",
            "--port",str(radio),"--channel","main","--seconds",str(seconds),"--"+kind+"-port",str(port),
            "--save-reference",folder/"sender",stdout=asyncio.subprocess.PIPE,stderr=asyncio.subprocess.PIPE)
        procs.append(send)
        async with asyncio.timeout(seconds+45):
            (_,warning),(report,error)=await asyncio.gather(listen.communicate(),send.communicate())
        row=dict(source=os.environ["SOURCE"],mode=kind,seconds=seconds,elapsed=round(time.monotonic()-start,4),
            sender_exit=send.returncode,receiver_exit=listen.returncode,report=json.loads(report) if report else None,
            sender_error=error.decode(errors="replace"),receiver_error=warning.decode(errors="replace"))
        write(folder/"transfer.json",row)
        print("transfer",row,flush=True)
        assert listen.returncode==0 and send.returncode==0 and report and not error, row
    finally:
        for child in reversed(procs):
            if child.returncode is None:
                child.kill()
                await child.wait()

def verify(out):
    master=out/"recording"/"tv.mp4"
    radio=out/"recording"/"radio.m4a"
    sound=read(out/"received.json")
    recorded=read(out/"recording"/"measurement.json")
    assert recorded["tv"]["sha256"]==digest(master) and recorded["radio"]["sha256"]==digest(radio)
    results=dict(media={},protocols={},source=os.environ["SOURCE"],seconds=recorded["seconds_requested"])
    common=["ffmpeg","-nostdin","-v","error","-xerror","-threads","1","-filter_threads","1"]
    for tag,media in (("tv",master),("radio",radio),("srt",out/"srt"/"received.mp4"),("rtmp",out/"rtmp"/"received.mp4")):
        pcm=subprocess.check_output([*common,"-i",media,"-map","0:a:0","-c:a","pcm_s16le","-f","s16le","pipe:1"])
        row=dict(bytes=media.stat().st_size,sha256=digest(media),samples=len(pcm)//2,pcm=hashlib.sha256(pcm).hexdigest())
        results["media"][tag]=row
        print(tag,row,flush=True)
        write(out/"streams.json",results)
    for mode in ("srt","rtmp"):
        folder=out/mode
        tx=read(folder/"transfer.json")
        sent=read(folder/"sender"/"sent.json")["sent"]
        # Compare the HLS television recording with the same sender's
        # reference as an additional, independently acquired recording.
        files=[folder/"received.mp4",master] if mode=="srt" else [folder/"received.mp4"]
        start=time.monotonic()
        proc=subprocess.run([sys.executable,"-B","scripts/radio-check-receiver.py",
            "--reference",folder/"sender","--received",*files],capture_output=True,timeout=550)
        checked=json.loads(proc.stdout)
        write(folder/"check.json",checked)
        results["protocols"][mode]=dict(exit=proc.returncode,elapsed=round(time.monotonic()-start,4),checked=checked,transfer=tx)
        write(out/"streams.json",results)
        print("checked",mode,checked,flush=True)
        assert sent["sha256"]==tx["report"]["reference_sha256"]==checked["reference"]["sha256"]
        assert sent["seconds"]==results["seconds"]==tx["seconds"]
        assert checked["verified"] and proc.returncode==0
        for count,(item,file) in enumerate(zip(checked["receivers"],files,strict=True)):
            assert item["verified"] and item["sha256"]==digest(file)
            assert item["video"]["matched_in_order"]==sent["seconds"]*30
            assert item["audio"]["matched_in_order"]*2048==sound["matching_pcm"]
    assert len(set(x["pcm"] for x in results["media"].values()))==1
    assert all(row["samples"]==sound["matching_pcm"] for row in results["media"].values())
    assert len(sound["voice_waveforms"])==len(turns)
    print("all channels",sound["matching_pcm"],len(turns),flush=True)

"""Two actual listeners on separate loopback transports for the station's second original programme."""
import asyncio,hashlib,json,os,socket,subprocess,sys,time
from pathlib import Path

turns=[
    ("F2", "유진", "start", "방송이 닿는 곳", "여기는 마스크 라디오입니다. 지금 제가 하는 이 말이, 여러분 귀에 온전히 닿았는지 어떻게 알 수 있을까요?"),
    ("M2", "지호", "rain", "녹음 버튼 두 개", "저라면 양쪽에서 녹음해 보겠어요. 하나는 여기 방송실에서, 다른 하나는 라디오를 듣는 쪽에서요."),
    ("F2", "유진", "booth", "똑같은 십육 초", "그래서 같은 방송을 녹화한 파일 두 개를 가져왔습니다. 나란히 놓고 보니 길이가 똑같아요. 둘 다 십육 초예요."),
    ("M2", "지호", "tide", "한 장씩 세어 보면", "보이는 라디오니까 화면도 한 장씩 세어 볼까요? 이쪽도 사백팔십 장, 저쪽도 사백팔십 장이네요."),
    ("F2", "유진", "booth", "서른여섯 장", "그런데 같은 시각의 그림을 비교해 보니, 작게 줄인 화면에서도 서른여섯 장이 달랐어요."),
    ("M2", "지호", "rain", "두 개의 종료 신호", "어쩐지요. 보내는 쪽도 받는 쪽도 정상으로 끝났다고 해서, 저도 그냥 넘어갈 뻔했어요."),
    ("F2", "유진", "booth", "방송실 안의 실험", "이건 방송실 안에서 한 실험이었어요. 신호를 조금씩 늦춰 보기도 하고, 중간에 길을 잠깐 막아 보기도 했죠."),
    ("M2", "지호", "tide", "일흔두 번의 수신", "조건을 바꿔 가며 모두 일흔두 번을 보냈습니다. 소리와 화면이 온전히 도착한 건 마흔세 번이었어요."),
    ("F2", "유진", "booth", "소리와 그림의 순서", "그래서 소리와 그림을 재생할 순서대로 묶은 뒤에 보냈어요. 같은 조건으로 한 번 더 해 봤더니 어땠죠?"),
    ("M2", "지호", "rain", "다시 받은 결과", "이번엔 일흔두 번 모두 맞았어요. 물론 한 컴퓨터 안에서 해 본 실험이니까, 바깥에서도 같을지는 더 들어 봐야죠."),
    ("F2", "유진", "booth", "마지막 한마디", "그래도 오늘은 이 마지막 한마디까지 꼭 남기고 싶어요. 끝까지 들어 주셔서 고맙습니다."),
    ("M2", "지호", "tide", "그럼 다시 들어 볼까요", "자, 이제 녹음한 걸 처음부터 다시 들어 볼까요? 지금까지 마스크 라디오, 방송실의 두 사람이었습니다."),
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
    with socket.socket(type=socket.SOCK_DGRAM if srt else socket.SOCK_STREAM) as bound:
        bound.bind(("127.0.0.1",0))
        port=bound.getsockname()[1]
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

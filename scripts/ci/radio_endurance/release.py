"""Force a committed withdrawal at two suspension points during the first guest block."""
import asyncio, hashlib, json, socket, sys, unittest, subprocess
from pathlib import Path
from unittest.mock import Mock, patch, AsyncMock
from array import array
out, tag = Path(sys.argv[1]), sys.argv[2]
sys.path.insert(0,str(Path("addons/tests").resolve()))
from test_radio_studio import LocalStudio, Output, Simulcast, State, PanelReply, FIRST, SEND
import air_live_actions
assert Path(air_live_actions.__file__).resolve()==Path("addons/radio/air_live_actions.py").resolve()
speech=(out/"test_guest.mp3").read_bytes()
decoded=subprocess.check_output(["ffmpeg","-nostdin","-v","error","-i",str(out/"test_guest.mp3"),"-ar","48000","-ac","1","-f","s16le","pipe:1"])
samples=array("h",decoded)
# Start inside speech. Both implementations use the same synthetic MP3.
position=max(range(0,len(samples)-4800,480),key=lambda x:sum(abs(i) for i in samples[x:x+2400]))
observed=[]

class Sample(LocalStudio):
    async def runTest(self):
        file=self.store.audio_dir/"test_guest.mp3"
        file.write_bytes(speech)
        output,_=self.grant(speech)
        question,ask,reply=self.answered_panel(file)
        profile=output.directory/"studio-output.toml"
        digest=hashlib.sha256(speech).hexdigest()
        profile.write_text(profile.read_text()+f'approved_panel_replies = {{"{reply["id"]}" = "{digest}"}}\n')
        self.store.start_segment(question["id"],self.at)
        self.at+=2
        self.store.finish_segment(question["id"],now=self.at)
        self.store.start_segment(reply["id"],self.at)
        self.at+=position/48000
        with patch.object(Output,"permission",side_effect=output.permission),patch.object(Simulcast,"start",autospec=True) as start:
            pub=await self.connect(SEND+"main&output=hls")
            await pub.receive_json()
            await pub.send_bytes(FIRST)
            await pub.receive_json()
            start.assert_called_once()
            live=start.call_args.args[0]
            self.addAsyncCleanup(live.sound.close)
            assert isinstance(live.latest().programme.cue.source,PanelReply)
            live.state=State.LIVE
            waiter=asyncio.Event()
            stopped=asyncio.Event()
            record=dict(stage=stage,sha256=digest,position=position,fps=live.picture.fps)
            def change(ch,reason,category,data):
                if reason=="panel_withdraw":
                    record["notified"]=True
            self.air.add_change_listener(change)
            async def retire(qid):
                assert qid==question["id"]
                waiter.set()
                await stopped.wait()
            pending=None
            async def withdraw():
                nonlocal pending
                assert pending is None
                pending=asyncio.create_task(self.air.panel_withdraw(actor="guest-c",ask_id=ask["id"]))
                await waiter.wait()
                assert not pending.done()
                assert not self.store.reply_origin_current(reply["id"],self.at,starting=True)
                record["visibility_while_pending"]=live.latest() is not None
                record["state_while_pending"]=live.state
                record["notified_while_pending"]=record.get("notified",False)
            original_block=live.sound.block
            async def block(cue,at):
                data=await original_block(cue,at)
                if cue is not None:
                    assert isinstance(cue.source,PanelReply)
                    record["decoded_peak"]=max(abs(s) for s in array("h",data))
                    record["decoded_bytes"]=len(data)
                    assert record["decoded_peak"]>100
                    if stage=="decode":await withdraw()
                return data
            process=Mock()
            async def hold():
                if stage=="picture":await withdraw()
            process.stdin.drain=AsyncMock(side_effect=hold)
            delivered=live._delivered
            def finish(*a,**k):
                delivered(*a,**k)
                live.state=State.CLOSED
            s,r=socket.socketpair()
            try:
                with s,r,patch.object(self.air.panel_mix,"retire",side_effect=retire),patch.object(live.sound,"block",side_effect=block),patch.object(live,"_delivered",side_effect=finish):
                    s.setblocking(False);r.setblocking(False)
                    async with asyncio.timeout(8):await live._encode(process,s,b"slate",self.root)
                    s.shutdown(socket.SHUT_WR)
                    data=bytearray()
                    async with asyncio.timeout(2):
                        while chunk:=await asyncio.get_running_loop().sock_recv(r,32768):
                            data.extend(chunk)
                    record.update(bytes=len(data),peak=max((abs(v) for v in array("h",data)),default=0),
                        sample_values=len(data)//2,nonzero=sum(v!=0 for v in array("h",data)),
                        state=live.state,frames=live.frames,sha=hashlib.sha256(data).hexdigest(),
                        first_picture=process.stdin.write.call_args.args[0]==FIRST)
                    (out/(tag+"-"+stage+".pcm")).write_bytes(data)
            finally:
                if pending:
                    pending.cancel()
                    result=await asyncio.gather(pending,return_exceptions=True)
                    record["cancelled"]=isinstance(result[0],asyncio.CancelledError)
                stopped.set()
                self.air.remove_change_listener(change)
            observed.append(record)
            print(record)
            (out/(tag+".json")).write_text(json.dumps(observed,indent=2)+"\n")
            if stage!="control":
                assert record["cancelled"]
                assert record["notified_while_pending"]==(tag=="candidate")
            if tag=="previous" or stage=="control":
                assert record["nonzero"]>0 and record["peak"]==record["decoded_peak"] and record["first_picture"]
            else:
                assert record["notified_while_pending"]
                assert not record["visibility_while_pending"]
                assert record["peak"]==0 and record["nonzero"]==0
                if stage=="decode":
                    assert record["frames"]==1 and record["bytes"]==len(live.sound.silence) and not record["first_picture"]
                if stage=="picture":
                    assert record["frames"]==record["bytes"]==0 and record["state"]==State.REVOKED
for stage in ("control","decode","picture"):
    if not unittest.TextTestRunner(verbosity=2).run(Sample()).wasSuccessful():
        raise SystemExit(1)

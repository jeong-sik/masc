"""Offline speaker, official CLI descriptor protocol. No provider or accounts."""
from pathlib import Path
import sys, json, unittest, logging
from unittest.mock import patch
sys.path.insert(0, str(Path("addons/tests").resolve()))
from test_radio_voice_desk import VoiceDeskTests,VoiceSynthesizer
version,folder=sys.argv[1:]
reports=[]
class Run(VoiceDeskTests):
    async def runTest(self):
        program=self.root/"masc"
        program.write_text("""#!/usr/bin/env python3
import os,sys
from pathlib import Path
args=sys.argv[1:]
assert args[0]=="voice-render"
address=Path(args[args.index("--base-path")+1])
with (address/"calls").open("ab") as log:log.write(b"x")
words=sys.stdin.buffer.read()
assert words in (b"only for the fixture", b"offline")
if "--status-fd" in args:
    fd=int(args[args.index("--status-fd")+1])
    os.write(fd,b"server_not_running" if words==b"offline" else b"provider_http_429")
print("some unrelated information provider_http_503",file=sys.stderr)
sys.exit(1)
""")
        program.chmod(0o700)
        synth=VoiceSynthesizer(self.store.audio_dir,base_path=self.root,runtime_tts=str(program),
                              dialogue_model="runtime",health=self.voice.health)
        def preset(speaker,words,dest,language,**kwargs):
            dest.write_bytes(b"data from the test preset")
            return True
        def status(report):
            runtime=next(i["failure"] for i in report["engines"] if i["engine"]=="runtime")
            return runtime
        with (patch.object(synth,"_synth_supertonic_sync",preset),
              patch("voice._probe_mp3_duration",return_value=1),
              self.assertLogs("radio.voice",level=logging.WARNING)as warnings):
            one,_=await synth.synthesize("collector","only for the fixture")
            first=await self.invoke("health")
            two,_=await synth.synthesize("collector","different line")
            second=await self.invoke("health")
        for name in (one,two):
            self.assertEqual((self.store.audio_dir/name).read_bytes(),b"data from the test preset")
        for v in [first,second]:
            self.assertEqual(v["latest_render"]["used"],"supertonic")
            self.assertTrue(v["latest_render"]["fallback"])
            self.assertEqual(v["elevenlabs_key"],"untested")
        a,b=status(first),status(second)
        result=dict(version=version,code=a["http_status"],second=b["http_status"],reason=a["reason"],
                    attempts=(self.root/"calls").stat().st_size,retained=a==b,
                    requested=first["latest_render"]["requested"],used=first["latest_render"]["used"],
                    fallback=first["latest_render"]["fallback"],stored=2,logged_unrelated="some unrelated"in str(warnings.output))
        other=VoiceSynthesizer(self.store.audio_dir,base_path=self.root,runtime_tts=str(program),
                               dialogue_model="runtime",health=self.voice.health)
        with self.assertLogs("radio.voice",level=logging.WARNING) as note:
            self.assertFalse(other._synth_runtime_tts_sync("collector","offline",self.root/"no-file.mp3"))
        third=await self.invoke("health")
        result.update(server_identified="server_not_running"in str(note.output),offline_code=status(third)["http_status"])
        self.assertIsNone(result["offline_code"])
        self.assertEqual(result["server_identified"],version=="change")
        print("Observed",result,flush=True)
        reports.append(result)
        self.assertEqual(result["attempts"],1)
        if version=="change":
            self.assertEqual([result["code"],result["second"],result["reason"]],[429,429,"http"])
            self.assertTrue(result["retained"])
            self.assertFalse(result["logged_unrelated"])
        else:self.assertIsNone(result["code"])
result=unittest.TextTestRunner(verbosity=2).run(unittest.TestSuite([Run("runTest")]))
Path(folder,version+"-tts.json").write_text(json.dumps(reports,indent=2))
if not result.wasSuccessful() or result.skipped:raise SystemExit(1)

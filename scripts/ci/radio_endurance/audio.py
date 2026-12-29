"""Run the FFmpeg-dependent radio regression, then inspect the resulting samples."""
import asyncio
import hashlib
import json
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest
root=Path.cwd()
sys.path[:0]=[str(root/f) for f in ('addons/radio','addons/tests','addons')]
from test_radio_web import MultiChannelWebReceiverTests
from media_vault import MediaVault
from models import TrackSource
from studio_output import Output, Permit
from studio_sound import Cue, Soundtrack, Sound, master
out=Path(sys.argv[1])
spot=out/"spot.mp3"

class Evidence(MultiChannelWebReceiverTests):
    async def asyncTearDown(self):
        try:
            choices=list(self.store.audio_dir.glob("*.mp3"))
            self.assertEqual(len(choices),1)
            shutil.copyfile(choices[0],spot)
        finally:
            await super().asyncTearDown()

name="test_commercial_spot_uses_expressive_voice_jingle_and_ducked_bgm"
r=unittest.TextTestRunner(verbosity=2).run(Evidence(name))
assert r.wasSuccessful() and not r.skipped
def run(*a):
    return subprocess.check_output(["ffmpeg","-v","error","-nostdin","-xerror",*a])
def samples(file):
    return run("-i",str(file),"-map","0:a:0","-ar","48000","-ac","1","-f","s16le","pipe:1")
async def test():
    fixture=MultiChannelWebReceiverTests()
    await fixture.asyncSetUp()
    try:
        f=fixture.root/"reference.mp3"
        run("-f","lavfi","-i","sine=frequency=1000:duration=8:sample_rate=48000","-c:a","libmp3lame","-b:a","128k",str(f))
        clean=samples(f)
        vault=MediaVault(fixture.store.db,fixture.root/"vault",clock=lambda:fixture.now)
        info=vault.register_existing("operator",{"title":"Station proof","file_path":str(f),"duration":8},allow_any_path=True)
        digest=info["asset_id"]
        assert hashlib.sha256(f.read_bytes()).hexdigest()==digest
        profile=fixture.data_dir/"studio-output.toml"
        profile.write_text(f'[channels.main]\nprofile="hd"\napproved_sha256=["{digest}"]\n')
        profile.chmod(0o600)
        permit=Output(fixture.data_dir,fixture.store.audio_dir,shutil.which("ffmpeg")).permission("main")
        assert isinstance(permit,Permit)
        track=fixture.store.upsert_track(track_id="vault:"+digest,source=TrackSource.VAULT,artist="Radio",title="Audio proof",seconds=8)
        copy=fixture.root/"unapproved.mp3"
        run("-f","lavfi","-i","sine=frequency=2000:duration=8:sample_rate=48000","-c:a","libmp3lame","-b:a","128k",str(copy))
        assert copy.stat().st_size==f.stat().st_size and samples(copy)[:6000]!=clean[:6000]
        first={"id":"local:"+"1"*64,"source":TrackSource.LOCAL,"local_path":str(copy)}
        source=master([(first,None),(track,None)],permit,fixture.root,vault)
        assert source is not None
        audio=Soundtrack(permit,2000)
        try:
            start,end=500/48000,3500/48000
            cue=Cue("edges",source,start,end)
            chunks=(await audio.block(cue,0))+(await audio.block(cue,2000/48000))
            (out/"edge.pcm").write_bytes(chunks)
            assert chunks[:1000]==chunks[-1000:]==bytes(1000)
            assert chunks[1000:-1000]==clean[:6000]
            assert any(chunks)
            changed=Cue("replace",source,2,9)
            before=await audio.block(changed,2)
            assert any(before)
            asset=vault.file_path(digest)
            raw=bytearray(asset.read_bytes())
            raw[5000]^=1
            asset.write_bytes(raw)
            after=await audio.block(changed,2+2000/48000)
            assert audio.state==Sound.UNREADABLE and after==bytes(4000)
        finally:
            await audio.close()
        commercial=samples(spot)
        assert len(commercial)>48000*2*3 and any(commercial)
        evidence={"method":name,"spot_bytes":spot.stat().st_size,"spot_samples":len(commercial)//2,
            "spot_seconds":len(commercial)/96000,"spot_source":"test doubles, synthetic 330 Hz input",
            "first_hz":2000,"approved_equivalent_hz":1000,"quiet_before":500,"matched_reference_samples":3000,"quiet_after":500,
            "muted_after_same_size_change":len(after)//2,"decoder_closed":audio.decoder is None}
        print(json.dumps(evidence))
        (out/"audio.json").write_text(json.dumps(evidence,indent=2)+"\n")
    finally:
        await fixture.asyncTearDown()
asyncio.run(test())

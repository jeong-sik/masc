"""Assemble the same local file set using only previously captured audio, video and subtitles."""
from pathlib import Path
from zipfile import ZipFile
import hashlib,json,sys,os,subprocess
root=Path(os.environ["RUNNER_TEMP"])/"local-radio"
root.mkdir()
requests=[
 {
  "label": "room",
  "id": 18265236391,
  "run": 52807661170,
  "commit": "6660f204ab3e39db9e58e2fab6a232c9c752325e",
  "driver": "f19b912924a80d65df524c011d79d430d5725fbd",
  "digest": "sha256:f7680238ce5d1be6fa5baa3d55aedc84aa4b812584f69759eebe7bd936598e0b",
  "files": {
   "club.mp4": "episode.ko.mp4",
   "club.vtt": "episode.ko.vtt",
   "club.m4a": "recording/radio.m4a"
  }
 },
 {
  "label": "long",
  "id": 18258679405,
  "run": 52793398301,
  "commit": "b2a8f79430d325f7f64bf7dc7c203844cccf83fe",
  "driver": "22f564283d37ee4afea2bf07554a02ad496e496d",
  "digest": "sha256:0c5d24a344b4344ee63d61c429c18617501636fe3b3c62c8ef18e4bec1477c07",
  "files": {
   "station.mp4": "episode.ko.mp4",
   "station.vtt": "episode.ko.vtt",
   "station.m4a": "recording/radio.m4a"
  }
 },
 {
  "label": "reading",
  "id": 18268590084,
  "run": 52812331201,
  "commit": "6660f204ab3e39db9e58e2fab6a232c9c752325e",
  "driver": "eec57d75397ac3a1e6f90db06cbeab51ea332f09",
  "digest": "sha256:5409136ca32abf3274331fcd2205c183afb27f63584f4b574ab2100024826c1c",
  "files": {
   "listen.html": "listen.html"
  }
 },
 {
  "label": "bell",
  "id": 18267447260,
  "run": 52815116012,
  "commit": "11c50736cac70f0ea7f77c43d91381efe4a6aaf4",
  "driver": "b8e73d1f1fbc43a8f64a6079b907e4fbf7ae4b7c",
  "digest": "sha256:7718bec5f69e5bec49a5884b21aebea60ab7f98cc0fb7d90114ea4b227a60996",
  "files": {
   "bell.m4a": "window.m4a",
   "draft.m4a": "draft.m4a",
   "bell.vtt": "window.ko.vtt",
   "draft.vtt": "draft.ko.vtt",
   "correction.mp3": "clarification.mp3"
  }
 },
 {
  "label": "final",
  "id": 18267198773,
  "run": 52815795801,
  "commit": "11c50736cac70f0ea7f77c43d91381efe4a6aaf4",
  "driver": "6898818bf23ad6cd1316edd7a0d68421bacae74a",
  "digest": "sha256:0f0109648187ccdc67b08249951b35fbc612de8b51eaafcdf66fb3fc439b4c90",
  "files": {
   "bell.mp4": "episode.ko.mp4",
   "bell-tv.vtt": "episode.ko.vtt",
   "bell-radio.m4a": "recording/radio.m4a"
  }
 },
 {
  "label": "bus",
  "id": 18270962139,
  "run": 52823250753,
  "commit": "e619b81a42af53e47c3bbb8cd9d466280f95fc46",
  "driver": "f0a0a308893f2293632519ebcc648a38785d22ee",
  "digest": "sha256:4bd9e9d95d64d4e136bbd73918b7e54bab2e32f536d29a63e50c44413e550cf2",
  "files": {
   "bus.mp4": "episode.ko.mp4",
   "bus.m4a": "recording/radio.m4a",
   "bus.vtt": "episode.ko.vtt",
   "bus-still.png": "received-2.png"
  }
 }
]
sha=lambda p:hashlib.sha256(p.read_bytes()).hexdigest()
for entry in requests:
    print("retrieve",entry["label"],flush=True)
    repo=os.environ["GITHUB_REPOSITORY"]
    p=root.parent/(entry["label"]+".zip")
    with p.open("wb") as z:
        subprocess.run(["gh","api",f"repos/{repo}/actions/artifacts/{entry['id']}/zip"],stdout=z,check=True)
    assert "sha256:"+sha(p)==entry["digest"]
    with ZipFile(p) as z:
        assert z.read("source.txt").decode().split()==[entry["commit"],entry["driver"]]
        for local,recording in entry["files"].items():
            (root/local).write_bytes(z.read(recording))
    p.unlink()
(root/"index.html").write_bytes(Path(__file__).with_name("room.html").read_bytes().rstrip(b"\n"))
files={p.name:sha(p) for p in root.iterdir()}
assert len(files)==20
(root/"measurements.json").write_text(json.dumps({"sha256":files},indent=2))
proof=root.parent/"proof"
# Measure the short response in isolation without adding a copy to the programme.
scratch=root.parent/"separate.zip"
with scratch.open("wb") as z:
    subprocess.run(["gh","api","repos/"+os.environ["GITHUB_REPOSITORY"]+"/actions/artifacts/18270292791/zip"],stdout=z,check=True)
assert "sha256:"+sha(scratch)=="sha256:b4ea0bdcd072e89725a07cf7539f364be309bc048558f0cd04ea5799f73bd86f"
with ZipFile(scratch) as z:
    clip=z.read("candidate-spoken_02.mp3")
    assert hashlib.sha256(clip).hexdigest()=="442bc46ee716ffd2150e25034d0ceff3b371cb28390bdc5e7ae6eccdf51a4a3f"
    (proof/"reaction.original.mp3").write_bytes(clip)
scratch.unlink()
(proof/"local.json").write_text(json.dumps(files,indent=2))

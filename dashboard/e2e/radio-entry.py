"""One local SQLite station and its current observation. No credentials."""
import asyncio
import json
from pathlib import Path
import sys
import tempfile
import tomllib

sys.path.insert(0, str(Path('addons/tests').resolve()))
from test_radio_receiver_version import (
    SAMPLE_STATION_TOML, ReceiverWatch, RadioWorker, RadioStore, LiveConfig, TrackSearcher,
    AirEngine, VoiceSynthesizer, RADIO, unused_port, start_web_servers, NOW,
)


async def exercise(root: Path) -> None:
    station = root / 'station'
    station.mkdir(mode=0o700)
    settings = station / 'station.toml'
    with settings.open('x') as f:
        f.write(SAMPLE_STATION_TOML)
    store = RadioStore(root / 'state')
    config = LiveConfig(station, dynamic_provider=store.list_dynamic_channels)
    air = AirEngine(store, config, VoiceSynthesizer(store.audio_dir), clock=lambda: NOW)
    watch = ReceiverWatch(RADIO)
    search = TrackSearcher(store, allow_youtube=False)
    worker = RadioWorker(store, config, search, air, receiver=watch)
    snapshot = lambda: worker.snapshot({'binding': {}, 'sources': []})['rows'][0]
    assert 'receiver_url' not in snapshot()['fields']
    primary, mirror = unused_port(), unused_port()
    while mirror == primary:
        mirror = unused_port()
    stop = await start_web_servers(store, config, search, air, port=primary, origin='https://fm.example',
                                   local_port=mirror, receiver=watch)
    try:
        manifest = tomllib.loads((RADIO / 'lane.toml').read_text())
        row = snapshot()
        assert row['fields']['receiver_url'] == 'http://127.0.0.1:' + str(mirror) + '/'
        payload = {'title':manifest['title'],'presentation':json.loads(manifest['interface']['presentation']),
                   'row':row}
        info = root / 'station.json'
        info.write_text(json.dumps(payload))
        proc = await asyncio.create_subprocess_exec(
            'pnpm', 'exec', 'tsx', 'e2e/radio-entry.mjs', str(info), cwd='dashboard',
        )
        result = await proc.wait()
        if result:
            raise SystemExit(result)
        n = store.db.execute('select count(*) from listener_requests').fetchone()[0]
        assert n == 0, n
    finally:
        await stop()
        assert 'receiver_url' not in snapshot()['fields']
        await air.shutdown()
        store.close()
    print('private receiver withdrawn on shutdown, no submissions')


if __name__ == '__main__':
    with tempfile.TemporaryDirectory() as root:
        asyncio.run(exercise(Path(root)))

# masc-sound

증명한 규칙(`tools/music-rules`)의 지시를 소리로 바꾼다. 브라우저의 소리 스레드에서 WebAssembly로 돌리려고 만들었다. 다른 크레이트를 쓰지 않는다. 배경은 `docs/rfc/RFC-music-plays-through-a-player-of-our-own.md`에 있다.

이 크레이트는 스스로 정하지 않는다. 어떤 음을 언제 시작하고 끝낼지, 어느 녹음을 낼지, 단계마다 얼마나 걸릴지는 규칙이 정한다. 여기서는 녹음을 읽고, 필터를 걸고, 음량을 곱해서 더한다. 따라갈 수 없는 지시가 오면 소리를 멈추고 원인을 돌려준다. 짐작해서 이어 가지 않는다.

아직 화면에 연결하지 않았다.

- `src/orders.rs`: 정수로 온 지시를 읽는다.
- `src/sound.rs`: 지시를 따르고, 나고 있는 음을 더한다.
- `src/voice.rs`: 녹음 하나를 읽어 음 하나를 만든다. 음량과 좌우 위치가 여기 있다.
- `src/filter.rs`: 음 하나의 높은 소리를 깎는다.
- `src/reverb.rs`, `src/chorus.rs`: 음들을 다 더한 뒤에 붙는 잔향과 코러스. `src/line.rs`는 둘이 쓰는 지연선이다.
- `src/envelope.rs`: 음 하나에서 움직이는 것. 음량과 음색의 변화, 떨림.
- `src/lib.rs`: 화면이 부르는 함수.

## 무엇과 비교하나

정답지는 FluidSynth 2.6.4다. masc가 악보 WAV를 FluidSynth로 만들기 때문에, 같은 곡은 화면에서도 같은 소리여야 한다. FluidSynth의 소스는 읽거나 옮기지 않았다. 소리만 재서 맞췄다. 2.6.0은 잔향이 4 ms 일찍 시작해서 이 비교를 통과하지 못한다.

```sh
cargo test --release --locked            # 말이 안 되는 지시
cargo build --release --locked --target wasm32-unknown-unknown --features fluidsynth-pitch
node tests/like_fluidsynth.mjs \
  target/wasm32-unknown-unknown/release/masc_sound.wasm 음원.sf2
```

마지막 명령은 `fluidsynth`가 있어야 돈다. 규칙 모듈과 WebAssembly를 화면에서처럼 이어서 돌린다. 음원의 모든 악기를 치고, 벤드·볼륨·페달·잔향 같은 조작 열다섯 가지를 해 본다. 그 전에 반복 구간을 여러 가지로 잘못 적은 음원을 하나 만들어 같은 자리를 되풀이하는지 본다(`tests/odd_loops.mjs`). 잔향과 코러스는 FluidSynth의 기본값대로 켠다. 0.034초짜리 구간들을 골라 파형이 얼마나 같은지(1이면 같다)와 크기 차이를 잰다. 0.99보다 다르거나 0.5 dB보다 차이 나는 구간이 200개 중 하나를 넘으면 실패한다. 0.9보다 다르거나 1 dB보다 차이 나는 구간은 하나만 있어도 실패한다. CI의 `Music sound`가 FluidSynth에 딸린 음원으로 이 비교를 돌린다.

## 일부러 다르게 둔 곳

- FluidSynth의 벤드는 끝까지 밀어도 127/128까지만 간다. 한 옥타브 벤드가 9센트 낮게 멈춘다. 여기서는 끝까지 간다.
- FluidSynth는 음높이에서 1센트보다 작은 부분을 버린다. 여기서는 버리지 않는다.
- FluidSynth는 음량을 0.1 dB 단위로 끊는다. 여기서는 끊지 않는다.
- FluidSynth는 소리가 0에 닿는 마지막 1.5 ms를 끊는다. 여기서는 그동안 줄여서 닫는다.
- 녹음이 반복 구간의 끝을 지난 자리에서 시작하면, FluidSynth는 구간 처음부터 내면서 첫 바퀴만 그 자리까지 더 읽는다. 여기서는 첫 바퀴도 구간 끝에서 돈다.

앞의 둘은 파형을 밀어서 다른 차이를 가린다. 그래서 비교할 때만 `fluidsynth-pitch`로 FluidSynth처럼 만든다.

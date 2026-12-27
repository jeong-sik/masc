# 기보한 위치와 실제로 연주하는 순서

2026-12-27에 공식 가이드와 Studio의 연주 경로를 대조했다.

- [반복과 이동](https://www.guitar-pro.com/docs/gp8/score/directions)은 앞선 연주에 따라 들르는 마디가 달라진다. 같은 마디가 여러 번 나오고, 건너뛴 괄호의 박자표는 소리가 나지 않는다.
- [박자와 조표](https://www.guitar-pro.com/docs/gp8/score/project/score-setup/keys)와 [템포와 메트로놈](https://www.guitar-pro.com/docs/gp8/audio/playback/tempo-metronome)에서 준비 박과 연주 중 클릭을 구분했다. 못갖춘마디 바로 다음의 온마디는 같은 박자에서도 새로 세야 한다.
- [서스테인](https://www.guitar-pro.com/docs/gp8/playeffects/external-effects/sustain-pedal)은 악보에 밟기와 떼기를 기록한다. [와와 페달](https://www.guitar-pro.com/docs/gp8/playeffects/external-effects/wah)은 필터 위치를 기호로 적는 별도 주법이다.

Studio는 alphaTab의 연주 순서를 사용한다. 현재 박자 변경 알림은 실제로 연주한 직전 마디와 일치하지 않을 수 있다. GP에 저장한 페달을 읽어도 컨트롤러 이벤트가 나가지 않는 경우도 있다. MIDI 파일과 오디오에 서로 다른 보정을 더하지 않고 연주 순서가 정해지는 단계에서 둘을 결정한다.

[시각 메트로놈과 준비 박](https://www.guitar-pro.com/docs/gp8/audio/playback/tempo-metronome)은 클릭 음량, 준비 길이, 반복 사이의 준비 박과 박 표시를 구분한다. Studio에서 재생 틱은 준비 박 동안 움직이지 않는다. 화면이 실제로 들리는 준비 박을 표시하려면 오디오 스레드가 보내는 재생 위치에 그 구간의 진행 정보도 필요하다.

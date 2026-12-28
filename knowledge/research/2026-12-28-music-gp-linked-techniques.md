# 연결 주법과 음높이 곡선을 다른 악보에 옮길 때

2026년 12월 28일에 Guitar Pro 8의 편집 설명과 Studio의 입력 경로를 대조했다.

- [슬라이드](https://www.guitar-pro.com/docs/gp8/playeffects/touch-effects/slides)의
  시프트와 레가토는 같은 줄의 두 음을 잇는다.
  시작과 끝을 따로 정하는 진입·이탈 슬라이드와 구분한다.
- [해머온과 풀오프](https://www.guitar-pro.com/docs/gp8/playeffects/touch-effects/legato)는
  손을 옮겨도 줄을 다시 뜯지 않는다. 음높이만 같아서는 이 관계를 확인할 수 없다.
- [벤드](https://www.guitar-pro.com/docs/gp8/playeffects/touch-effects/bends)는
  높이와 음표 안에서 바뀌는 시점을 모두 가진다. 음 하나의 벤드와 화음 전체에
  걸리는 트레몰로 암은 따로 기록한다.

Studio가 사용하는 alphaTab 1.9.0의 `Note.finish`는 같은 줄의 다음 음을
다시 찾아 슬라이드와 해머온·풀오프를 잇는다. 파일에 표시가 있어도
연결할 음을 못 찾으면 이 표시가 없어질 수 있다.
`GpifWriter`가 쓰는 벤드와 암에는 시작과 끝, 중간의 높이와 시점이 있다.
소리 파일과 제조사 앱에서 같은 소리가 난다는 뜻은 아니다.

다른 창에는 음표 식별자나 GPIF 원문을 보낼 필요가 없다.
시작음과 마지막 음을 함께 보냈는지, 대상 악기에서도 같은 음이 이어지는지,
복사 뒤 다시 읽은 곡선이 본래 곡선과 같은지 확인한다.

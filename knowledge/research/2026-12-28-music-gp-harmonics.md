# 다른 악보로 옮길 때 하모닉스의 음높이

2026년 12월 28일에 Guitar Pro 8의 [하모닉스 안내](https://www.guitar-pro.com/docs/gp8/playeffects/harmonics-percussive-effects/harmonics)와 Studio의 읽기·쓰기 경로를 대조했다.

자연 하모닉스는 개방현의 위치에 가볍게 손을 댄다.
인공 하모닉스는 누른 음과 손을 댄 위치가 따로 있다.
누른 프렛만 옮기면 소리가 달라진다.
울리는 음높이만 맞춰도 연주자가 손을 대는 곳은 달라질 수 있다.

Studio가 쓰는 alphaTab 1.9.0의 [Note.calculateRealValue](https://github.com/CoderLine/alphaTab/blob/v1.9.0/packages/alphatab/src/model/Note.ts#L678-L725)는
자연 하모닉스의 음정을 개방현에 더한다.
다른 종류는 줄과 프렛으로 얻은 기본 음에 더한다.
[GPIF 판독기](https://github.com/CoderLine/alphaTab/blob/v1.9.0/packages/alphatab/src/importer/GpifParser.ts#L2404-L2440)가
종류와 닿는 지점을 따로 읽는다.
[음정 계산](https://github.com/CoderLine/alphaTab/blob/v1.9.0/packages/alphatab/src/model/ModelUtils.ts#L403-L450)에서는
서로 다른 위치가 같은 음높이가 되기도 한다.

따라서 기본 음, 하모닉스의 종류, 닿는 위치와 실제 음높이를 각각 비교한다.
라이브러리가 읽은 음악 값의 일치는 실제 악기의 음색과 발음까지 보증하지 않는다.

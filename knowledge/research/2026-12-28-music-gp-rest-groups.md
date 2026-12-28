# 여러 마디 쉼표와 실제 마디 수

2026-12-28에 [Guitar Pro 8 마디 관리](https://www.guitar-pro.com/docs/gp8/score/bars)와
[alphaTab의 여러 마디 쉼표](https://next.alphatab.net/docs/features/render/multi-bar-rests)를 읽고
Studio가 쓰는 alphaTab 1.9.0의 구현을 확인했다.

- 한 악기가 여러 마디 쉬면 파트보에 그 길이를 숫자로 적을 수 있다.
  총보와 파트보의 쉼표를 항상 같은 방식으로 묶을 수는 없다.
  다른 악기가 그동안 연주할 수 있기 때문이다.
- [PartConfiguration](https://github.com/CoderLine/alphaTab/blob/v1.9.0/packages/alphatab/src/importer/PartConfiguration.ts#L61-L94)은
  맨 앞 보기에서 총보 설정을, 뒤의 보기에서 트랙별 설정을 읽는다.
  같은 파일에서 각 보표의 오선보·TAB 등 표기 방식도 읽는다.
- [ModelUtils](https://github.com/CoderLine/alphaTab/blob/v1.9.0/packages/alphatab/src/model/ModelUtils.ts#L489-L610)는
  실제로 그릴 트랙이 하나일 때 그 파트의 설정을 쓴다.
  둘 이상이면 총보 설정을 쓰고 표시 중인 보표의 연주를 확인한다.
  구간과 반복, 빠르기 변경 등에서 묶음을 나눈다.
- [StaffSystem](https://github.com/CoderLine/alphaTab/blob/v1.9.0/packages/alphatab/src/rendering/staves/StaffSystem.ts#L1546-L1575)은
  한 단의 그리기 단위마다 마디 좌표를 남긴다.
  묶음을 하나로 표시하면 중간 마디의 독립 좌표가 없다.
  편집기는 재생과 선택에 원래의 마디 번호를 쓴다.

화면과 인쇄에서 마디 수를 지정해 조판할 때는 기보한 마디 수를 센다.
실제 악보의 음표·쉼표, 도돌이표, 녹음 시각은 바꾸지 않는다.

## 가로 한 줄의 좌표

[가로 배치 코드](https://github.com/CoderLine/alphaTab/blob/v1.9.0/packages/alphatab/src/rendering/layout/HorizontalScreenLayout.ts#L98-L122)는
묶을 마디를 첫 칸에 넘긴 뒤에도 입력을 한 마디씩 순회한다.
[6마디로 확인한 결과](https://github.com/jeong-sik/masc/actions/runs/52276157020/job/161665145216)
2~5마디가 쉬면 여러 단 보기에서 칸 3개를 얻고 가로 한 줄에서는 6개를 얻었다.
가로에서는 연주할 마디마다 한 칸과 한 기호가 대응해야 한다.

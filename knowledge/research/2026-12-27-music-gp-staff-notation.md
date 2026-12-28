# 악보 사본에 남기는 표기와 읽을 때 고르는 표기

2026-12-27, Guitar Pro 8 공식 [트랙 표기](https://www.guitar-pro.com/docs/gp8/score/track-settings/track-notation)와 [표시 설정](https://www.guitar-pro.com/docs/gp8/display-options/notations)을 확인했다.
트랙마다 오선보, 타브 악보(TAB), 리듬 슬래시, 숫자보를 조합한다.
상하 두 보표를 쓰는 피아노도 트랙 단위에서 다룬다.
[숫자보](https://www.guitar-pro.com/docs/gp8/score/note/jianpu)는 타악기에 쓰지 않는다.

alphaTab의 PartConfiguration은 첫 보표의 표기 선택을
트랙 안의 모든 보표에 적용한다. 숫자보와 리듬 슬래시에서는
여러 성부와 화음 전체가 드러나지 않는다. 단조의 으뜸음 숫자도
제조사 표기와 차이가 있다. 실제 파일의 표기와 화면에서 선택한 음을
확인하기 위한 보조 표기가 서로 바뀌면 안 된다.

[숫자보와 온쉼표에 관한 보고](https://github.com/CoderLine/alphaTab/issues/2803)와
[첫 대시보드 검사](https://github.com/jeong-sik/masc/actions/runs/52106954974/job/161121005390)를 대조했다.
1.8.4는 긴 쉼표의 빔을 배치하면서 존재하지 않는 음표의 좌표를 찾는다.
숫자보에 온쉼표를 넣고 다음 마디에서 두 번째 성부를 사용하면
첫 마디부터 선택할 좌표를 돌려받지 못했다.
[1.9.0 변경 내역](https://alphatab.net/docs/releases/release1_9)에 이 오류 수정이 있다.
같은 판에서 음표의 미지정 속성, 마디 번호, 박자 클릭과
GP3~5 문자열 처리도 달라져 대시보드와 배포용 패키지를 함께 확인한다.

## 건반과 GP의 줄 정보

[GP 내보내기 문서](https://alphatab.net/docs/features/export/export-to-guitar-pro-7)는
1.9부터 피아노 등 조율이 없는 파트의 음에도 GP에 필요한 줄과 프렛을 적는다고 한다.
[기록 코드](https://github.com/CoderLine/alphaTab/blob/v1.9.0/packages/alphatab/src/exporter/GpifWriter.ts)는
보표별 조율과 임시 운지를 만든다. 소리가 피아노이거나 TAB이 숨겨진 기타도 있다.
따라서 채널 프로그램과 표시 설정으로 원래 입력 방식을 복구할 수 없다.
마디의 다섯 번째 성부부터는 내보낼 자리가 없을 때 사라질 수 있다.

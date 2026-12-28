# PowerTab 1.7 악보의 입력 형식

2026-12-27에 공개 문서와 원제작자·후속 편집기 소스를 확인했다.
[Guitar Pro 8](https://www.guitar-pro.com/docs/gp8/import-export/import/import-musicxml-powertab-tabledit)은
PowerTab을 가져와 편집하는 기능을 안내한다.
[Power Tab Editor](https://powertab.github.io/)는 1.7의 후속 편집기다.
새 형식 `.pt2`와 기존 형식 `.ptb`를 구분한다.
Studio가 사용하는 alphaTab의 기본 판독기에는 PTB가 없다.

## 근거와 한계

독립된 공식 PTB 표준 문서는 확인하지 못했다.
Brad Larsen의 [공개 판독기](https://github.com/powertab/ptparser)는
파일 구조를 확인하는 근거로만 쓴다.
[프로젝트 목록](https://sourceforge.net/projects/ptparser.berlios/)의 BSD 표기와
[파일별 wxWindows 표기](https://github.com/powertab/ptparser/blob/master/powertabfileheader.cpp#L1-L30)가 다르다.
[현재 편집기](https://github.com/powertab/powertabeditor)는 GPL-3.0이다.
제삼자 구현을 복사하거나 묶어 배포하지 않는다.
실제 곡과 공개 악보 파일을 받지 않았다. 아래 정보는 소스 대조 근거다.
제조사 앱에서 저장한 파일과의 일치 여부는 별도로 확인해야 한다.

- [헤더](https://github.com/powertab/ptparser/blob/master/powertabfileheader.cpp#L424-L537)의
  시작 바이트는 `ptab`이다. 리틀 엔디언 버전 번호 4가 편집기 1.7에 해당한다.
  곡은 발매 방식과 저자 구분에 따라 필드가 달라진다. 레슨은 제목과 부제, 분류와 난이도, 저자와 설명을 담는다.
- [Microsoft MFC 저장 형식](https://learn.microsoft.com/en-us/cpp/mfc/tn002-persistent-object-data-format?view=msvc-170)과
  [PTB의 객체 기록](https://github.com/powertab/ptparser/blob/master/powertaboutputstream.cpp#L165-L269)을 대조했다.
  클래스와 객체는 하나의 순번을 쓴다. 클래스명과 스키마를 먼저 기록하고 이후 같은 종류는 번호로 가리킨다.
  [문자열과 개수](https://github.com/powertab/ptparser/blob/master/powertabinputstream.cpp#L32-L118)의 길이 표시는 서로 다르다.
  원제작자의 ANSI 표기만으로 지역별 문자 인코딩을 알 수 없다.
  [후속 편집기](https://github.com/powertab/powertabeditor/blob/master/source/formats/powertab_old/powertabdocument/powertabinputstream.cpp#L50-L65)는 ISO-8859-1로 해석한다.
- [문서](https://github.com/powertab/ptparser/blob/master/powertabdocument.cpp#L220-L258)에
  기타·베이스 악보가 차례로 있고 끝에 [글꼴 세 건](https://github.com/powertab/ptparser/blob/master/powertabdocument.h#L21)이 있다.
  [각 악보](https://github.com/powertab/ptparser/blob/master/score.cpp#L133-L160)는
  악기부터 단까지 여덟 목록을 가진다.
  [악기](https://github.com/powertab/ptparser/blob/master/guitar.cpp#L174-L190)의 카포와
  [조율](https://github.com/powertab/ptparser/blob/master/tuning.cpp#L35-L58)의 표시 이조를 구분한다.
  [후속 편집기의 연주](https://github.com/powertab/powertabeditor/blob/master/source/midi/midifile.cpp#L400-L418)는 표시 이조를 피치에 더하지 않는다.
  [악기 배정](https://github.com/powertab/ptparser/blob/master/guitarin.cpp#L160-L197)은 보표와 리듬 슬래시에 서로 다른 비트 집합을 쓴다.
- [단](https://github.com/powertab/ptparser/blob/master/system.cpp#L123-L154)의 끝선은 한 바이트다.
  시작선과 내부 [마디선](https://github.com/powertab/ptparser/blob/master/barline.cpp#L111-L126)은
  위치, 조표, [박자표](https://github.com/powertab/ptparser/blob/master/timesignature.cpp#L247-L312), 구간 표식을 포함한다.
  [빠르기](https://github.com/powertab/ptparser/blob/master/tempomarker.h#L32-L69)는 기준 음표와 분당 횟수를 따로 담는다.
- [보표](https://github.com/powertab/ptparser/blob/master/staff.cpp#L188-L201)에 두 성부가 있다.
  [박](https://github.com/powertab/ptparser/blob/master/position.h#L54-L127)의 위치는 단 안의 기보 칸이다.
  길이는 음가와 점, [잇단음](https://github.com/powertab/ptparser/blob/master/position.cpp#L305-L315)으로 구한다.
  [음표](https://github.com/powertab/ptparser/blob/master/note.h#L38-L128)의 첫 바이트에 줄과 프렛이 함께 있다.
  높은 줄부터 0으로 센다. [프렛 상한](https://github.com/powertab/ptparser/blob/master/note.cpp#L23-L32)은 29다.
  [붙임줄](https://github.com/powertab/powertabeditor/blob/master/source/midi/midifile.cpp#L957-L984)은 도착음에 표시한다.

TablEdit 제작자는 [MuseScore 논의](https://github.com/musescore/MuseScore/issues/26144)에서
일부 개발자에게만 규격을 공유했다고 설명했다. 여기서는 TEF를 직접 판독하지 않는다.
공개된 교환 경로로 [TablEdit의 MusicXML 내보내기](https://tabledit.com/help/english/file_menu.shtml)가 있다.

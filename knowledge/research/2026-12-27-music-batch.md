# Music Studio에서 여러 악보를 사본으로 변환하기

2026-12-27에 [Guitar Pro 8의 일괄 변환](https://www.guitar-pro.com/docs/gp8/import-export/import/batch-converter)을 확인했다.
사용자가 폴더와 하위 폴더 포함 여부, 대상 형식을 고른다.
예상 건수와 진행 상황을 본 뒤 파일별 문제를 확인한다.
Guitar Pro 1~6 파일을 새 GP 파일로 옮기며 원본은 그대로 남긴다.

Studio의 단일 악보 편집기는 GP3~5와 GPX를 읽어 GP로 옮긴다.
GP7·8은 첨부와 기보를 보존하려고 원래의 압축 파일을 쓴다.
MusicXML, MXL과 AlphaTex도 편집기에서 연다.
같은 판독기와 기록기를 쓰면 파일 하나씩 열 때와 결과를 대조할 수 있다.

[기타 악보 가져오기](https://www.guitar-pro.com/docs/gp8/import-export/import/import-musicxml-powertab-tabledit)에 나온
PowerTab, TablEdit와 GP1·2는 이 변경에서 읽지 않는다.
텍스트 TAB은 튜닝과 음길이를 결정해야 한다. 자동으로 가정하면
해석이 바뀌므로 기존 한 곡씩 확인하는 창에 남긴다.
브라우저에서 저장할 때는 사본과 보고서를 한 ZIP에 넣는다.
선택한 파일 외에는 읽지 않고 사용자 기기의 디렉터리에 직접 쓰지 않는다.

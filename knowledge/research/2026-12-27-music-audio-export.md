# 선택한 악보와 트랙을 소리 파일로 저장하기

2026-12-27에 [Guitar Pro 8의 오디오 내보내기](https://www.guitar-pro.com/docs/gp8/import-export/export/export-audio)를 확인했다.
전체와 선택 구간, 트랙별 출력, 준비 박과 클릭 포함 여부를 따로 고른다.
지원 형식은 WAV, AIFF, MP3, OGG, FLAC이다. 압축 음질과 비트율 방식,
평균 제곱근(RMS) 기준의 음량 조절을 별도 항목으로 다룬다.
Studio의 재생기는 선택한 시작점 앞에서 울린 음을 보존하기 위해
곡의 처음부터 소리를 만들고 시작점 이전의 표본을 버린다.

- [AIFF 사양](https://mmsp.ece.mcgill.ca/Documents/AudioFormats/AIFF/AIFF.html)의
  FORM, COMM과 SSND에 스테레오 PCM을 기록할 수 있다.
  WAV와 표본의 바이트 순서가 다르다. 원래의 표본을 채널별로 비교할 수 있다.
- [브라우저용 인코더의 API](https://github.com/cp949/wasm-media-encoders/tree/main/packages/wasm-media-encoders)와
  [패키지 1.2.0](https://www.npmjs.com/package/@cp949/wasm-media-encoders/v/1.2.0)을 대조했다.
  LAME, libvorbis, libFLAC을 WebAssembly로 쓴다.
  MP3 고정 비트율과 가변 음질을 선택할 수 있다. 평균 비트율 모드는 제공하지 않는다.
  분할 입력 뒤 MP3와 FLAC의 파일 앞부분은 종료 시점에 고쳐야 한다.
  인코더는 기기에서 실행하고 표본을 서버로 보내지 않는다.
  배포에 포함할 각 라이브러리의 출처와 고지문은 패키지의
  THIRD-PARTY-LICENSES에서 확인한다.
- [ZIP 스트리밍](https://github.com/101arrowz/fflate#streaming-zip)으로
  각 트랙의 결과를 차례로 넣는다. 한 곡을 여러 악기로 동시에 렌더링할 때보다
  시간이 길어도 한 번에 한 트랙만 렌더링해 준비할 음원과 메모리를 줄인다.

실측은 합성 시험으로 한정한다. 어떤 음원과 이펙트를 쓰느냐에 따라
같은 기보의 소리도 달라진다. 다른 앱과 음색이 같다고 판정하지 않는다.

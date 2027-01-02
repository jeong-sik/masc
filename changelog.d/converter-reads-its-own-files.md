### Fixed

- **`umask 077` 인 터미널에서 설치해도 산출물을 내보낼 수 있다**: 변환 이미지에 든 파일의 권한이 설치한 터미널의 `umask` 를 따라가서, 변환기가 자기 파일을 못 읽고 모든 내보내기가 「document renderer produced invalid output」으로 실패했다. 이제 이미지를 만들 때 권한을 직접 정한다. 다시 설치하거나 `masc document-renderer-setup` 을 실행하면 변환 이미지가 새로 만들어진다.

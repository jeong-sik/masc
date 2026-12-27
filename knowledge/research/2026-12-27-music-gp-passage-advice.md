# 기보의 어느 부분을 보고 작곡을 돕는가

2026-12-27에 Guitar Pro 8 가이드와 Music Studio의 코드 경로를 대조했다.

- [선택하기](https://www.guitar-pro.com/docs/gp8/basics/first-steps/click)는 박과 구간, 트랙을 구분한다. Studio에서 박으로 고른 범위는 마디 전체보다 작을 수 있다.
- [코드 다이어그램](https://www.guitar-pro.com/docs/gp8/tools/chords-diagrams)은 근음과 베이스를 따로 다룬다. F/A에서 A가 베이스라도 F가 근음이다.
- [조표](https://www.guitar-pro.com/docs/gp8/score/project/score-setup/keys)와 [스케일 도구](https://www.guitar-pro.com/docs/gp8/tools/scales)를 함께 봤다. 구간 안에 조성이 여럿이면 구간 전체를 한 음계로 설명하기 어렵다. 숫자가 높아도 특정 조성을 확정하는 근거는 아니다.
- [음계도](https://www.guitar-pro.com/docs/gp8/tools/scales-diagrams)는 선택음과 지판의 관계를 보여 준다.

현재 Studio의 재생은 스윙을 반영한 박의 경계를 계산한다. 반면 GP 작곡 화면과 Keeper 질문은 선택 마디 전체를 사용한다. 질문은 프로젝트에서 허용한 Keeper에게만 보내며 music_read_notes의 범위는 트랙과 시작 틱, 끝 틱으로 정한다. 같은 트랙의 다른 성부까지 분리해 전송하는 기능은 없다.

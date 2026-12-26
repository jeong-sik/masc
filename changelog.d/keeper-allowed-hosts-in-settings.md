### Added

- Keeper settings: a Keeper whose network is "Allowed hosts only" has its list of hosts under Hosts it may reach (접속을 허용한 주소). The choice could be made on this screen and the list only in `runtime.toml`, so a Keeper given the choice alone reached nothing. The card also says that a Keeper that is on has to be turned off and on once after the choice.

### Fixed

- Keeper settings: "Allowed hosts only" is not offered with Microsandbox or nerdctl Kata, which cannot hold a Keeper to a list. The sandbox of a Keeper saved that way did not start.

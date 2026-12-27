
val negb : bool -> bool

type decision =
| Deliver
| Wait
| Retire

val route : bool -> bool -> decision

val prepare : bool -> bool -> bool -> bool -> bool -> bool -> decision

val returning : bool -> bool -> bool -> decision

val guest :
  bool -> bool -> bool -> bool -> bool -> bool -> bool -> bool -> decision

val together : decision -> decision -> decision

val presenter : bool -> bool -> bool -> bool -> bool -> bool

val booking : bool -> bool -> bool -> bool -> bool -> decision

val cover : bool -> bool -> bool -> bool -> bool -> bool -> decision

val reply : bool -> bool -> bool -> bool -> bool -> decision

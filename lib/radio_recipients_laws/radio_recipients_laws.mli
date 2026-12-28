
val negb : bool -> bool



val map : ('a1 -> 'a2) -> 'a1 list -> 'a2 list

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

type interval =
| Silence
| Covering
| Between_cuts
| Other_audio

type backlog =
| Empty
| Bulletins
| Committed

val heard_during : interval -> bool -> bool -> bool -> bool -> decision

val in_break : bool -> bool -> backlog -> decision -> decision -> decision

val first_copy : bool -> bool -> bool

type reader =
| At_mic
| At_desk
| Unnamed

val story_for : reader -> bool -> bool -> bool -> bool -> decision

val audience : 'a1 option -> 'a1 list -> ('a1 * bool) list

type mailing =
| No_letter
| First_edition
| After_receipt

val announce : bool -> bool -> bool option -> mailing

val calendar : bool -> bool -> bool -> bool option -> decision

type invitation =
| No_call
| Preview
| Direct
| Shared

val invite : bool -> bool -> bool -> bool -> bool -> invitation

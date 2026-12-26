
type answer = { is_im : bool option; is_mpim : bool option;
                is_private : bool option; is_ext_shared : bool option;
                is_pending_ext_shared : bool option }

type kind =
| Direct_message
| Group_message
| Private_channel
| Public_channel

val said_yes : bool option -> bool

val kind_of : answer -> kind option

val other_organizations : answer -> bool option

val with_owner :
  ('a1 -> 'a1 -> bool) -> answer -> 'a1 option -> 'a1 option -> bool option

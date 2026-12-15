
type ('text, 'generation) request = { operation : 'text; source : 'text;
                                      incarnation : 'generation;
                                      reason : 'text }

type ('text, 'generation) evidence = { operation_id : 'text;
                                       source_ref : 'text;
                                       admitted : 'generation;
                                       reason_ref : 'text;
                                       transition_ref : 'text }

val project :
  ('a1 -> 'a1) -> (('a1, 'a2) request -> 'a1) -> ('a1, 'a2) request -> ('a1,
  'a2) evidence

val current :
  ('a1 -> 'a1 -> bool) -> ('a2 -> 'a2 -> bool) -> ('a1, 'a2) request -> ('a1,
  'a2) request -> bool

val compact :
  ('a1 -> 'a1 -> bool) -> ('a2 -> 'a2 -> bool) -> ('a1 -> 'a1) -> (('a1, 'a2)
  request -> 'a1) -> ('a1, 'a2) evidence -> ('a1, 'a2) request -> bool

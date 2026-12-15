
type ('text, 'generation) request = { operation : 'text; source : 'text;
                                      incarnation : 'generation;
                                      reason : 'text }

type ('text, 'generation) evidence = { operation_id : 'text;
                                       source_ref : 'text;
                                       admitted : 'generation;
                                       reason_ref : 'text;
                                       transition_ref : 'text }

(** val project :
    ('a1 -> 'a1) -> (('a1, 'a2) request -> 'a1) -> ('a1, 'a2) request ->
    ('a1, 'a2) evidence **)

let project reason_digest transition_digest r =
  { operation_id = r.operation; source_ref = r.source; admitted =
    r.incarnation; reason_ref = (reason_digest r.reason); transition_ref =
    (transition_digest r) }

(** val current :
    ('a1 -> 'a1 -> bool) -> ('a2 -> 'a2 -> bool) -> ('a1, 'a2) request ->
    ('a1, 'a2) request -> bool **)

let current same same_generation recorded candidate =
  (&&)
    ((&&)
      ((&&) (same recorded.operation candidate.operation)
        (same recorded.source candidate.source))
      (same_generation recorded.incarnation candidate.incarnation))
    (same recorded.reason candidate.reason)

(** val compact :
    ('a1 -> 'a1 -> bool) -> ('a2 -> 'a2 -> bool) -> ('a1 -> 'a1) -> (('a1,
    'a2) request -> 'a1) -> ('a1, 'a2) evidence -> ('a1, 'a2) request -> bool **)

let compact same same_generation reason_digest transition_digest stored candidate =
  let expected = project reason_digest transition_digest candidate in
  (&&)
    ((&&)
      ((&&)
        ((&&) (same stored.operation_id expected.operation_id)
          (same stored.source_ref expected.source_ref))
        (same_generation stored.admitted expected.admitted))
      (same stored.reason_ref expected.reason_ref))
    (same stored.transition_ref expected.transition_ref)

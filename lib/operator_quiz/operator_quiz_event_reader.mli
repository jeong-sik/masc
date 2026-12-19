(** A log line read back as an event, as strictly as the 0.6.x Python
    worker read it: a line with an unknown event or field, or a field of
    another shape, is refused with the words that worker used. *)

val of_json : Yojson.Safe.t -> (Operator_quiz_event.t, Operator_quiz_parts.log_error) result
(** The event a line holds. Refused: a value that is not an object
    (["an event must be an object"]), an [event] this package does not write
    (["event 'x' is not an event of this package"]), and every field rule
    of that worker. Two rules are stricter than Python's: [output] must
    name an exact output of the package, where Python took any non-blank
    text, and an object naming a key twice is refused, where Python kept
    the last: the event itself, and every object at any depth inside
    [posed.question] and [answer_received.responder], the two fields kept
    as written (["posed.question names header twice"]). *)

(** The event a GitHub-style sender names in its [X-GitHub-Event] header, such
    as [pull_request], [release] or [ping]. The body does not carry it. Gitea
    and Forgejo send the same header beside their own, and masc's own github_v1
    deliveries name [masc.patchbay].

    The signature covers only the body, so the name is as trustworthy as the
    delivery ID beside it: a sender that holds the secret chose both. *)
type t = private Pull_request | Other of string
(** Classify the event exactly once on HTTP intake or journal replay.
    Other tokens remain distinct for evidence and redelivery checks.
    None of them can stand for a pull request. *)

val of_headers : (string * string) list -> (t, string) result
(** The one [X-GitHub-Event] value. A missing header, two of them, or a value
    that is not an HTTP token (RFC 9110 §5.6.2) is an error. *)

val restore : string -> (t, string) result
(** Reads a name this module wrote, with the same rule. *)

val to_string : t -> string

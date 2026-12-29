(** Closed sum type for keeper path-check errors emitted by
    Exec policy path validators.

    Before this module, path containment errors were rendered as ad-hoc
    [Printf.sprintf] strings at multiple emit sites and classified
    downstream via [String_util.contains_substring] grep — the
    classifier anti-pattern called out in #9521 and tracked as
    Workaround Rejection Bar signature #2 (string/substring classifier
    boosted instead of removed).

    One typed variant per emit category: an exhaustive [match] forces
    new variants to update all callers at compile time. *)

type t =
  | Path_outside_whitelist of
      { path : string
      ; for_keeper_command : bool
      }
      (** Spatial whitelist rejection — path resolved outside the
          union of [/tmp], [workdir]/[cwd], and [sandbox_workspace_root].
          [for_keeper_command]: argv-role context vs generic file
          read/write. *)

val to_message : t -> string
(** Render the user-facing error message — keeps the prior wording
    so downstream tools that match on these messages keep their
    contract. *)


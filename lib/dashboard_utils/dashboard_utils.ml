let parse_iso_opt = function
  | Some raw when String.trim raw <> "" -> Masc_domain.parse_iso8601_opt raw
  | _ -> None

let first_some a b = match a with Some _ as v -> v | None -> b

let member_assoc key json =
  match json with
  | `Assoc fields -> (match List.assoc_opt key fields with Some v -> v | None -> `Null)
  | _ -> `Null

let string_field ?(default = "") key json =
  match member_assoc key json with
  | `String v -> v
  | _ -> default

(** Dashboard tone — severity indicator for UI rendering.
    ADT eliminates catch-all patterns and enforces exhaustive matching.
    Serialized to string at JSON boundaries only. *)
type tone = Tone_ok | Tone_warn | Tone_bad

let string_of_tone = function
  | Tone_ok -> "ok"
  | Tone_warn -> "warn"
  | Tone_bad -> "bad"

let tone_of_string = function
  | "ok" -> Some Tone_ok
  | "warn" -> Some Tone_warn
  | "bad" -> Some Tone_bad
  | _ -> None

let tone_rank = function
  | Tone_bad -> 2
  | Tone_warn -> 1
  | Tone_ok -> 0

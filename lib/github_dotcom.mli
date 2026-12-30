(** The public GitHub.com API shared by repository reads, webhook
    registration and delivery lookups. *)
val rest_api_url : string
val repository : string -> (string * string, string) result
(** An exact owner/repository slug suitable for two literal URL segments.
    Registration forms can trim surrounding whitespace before validating. *)

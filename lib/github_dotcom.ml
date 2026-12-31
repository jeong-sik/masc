let rest_api_url = "https://api.github.com"

let validate_github_owner owner =
  let len = String.length owner in
  len >= 1
  && len <= 39
  && owner.[0] <> '-'
  && owner.[len - 1] <> '-'
  && String.for_all
       (function
         | 'a' .. 'z' | 'A' .. 'Z' | '0' .. '9' | '-' -> true
         | _ -> false)
       owner
;;

let validate_github_repo repo =
  let len = String.length repo in
  len >= 1
  && len <= 100
  && repo <> "."
  && repo <> ".."
  && String.for_all
       (function
         | 'a' .. 'z' | 'A' .. 'Z' | '0' .. '9' | '-' | '_' | '.' -> true
         | _ -> false)
       repo
;;

let repository slug =
  match String.split_on_char '/' slug with
  | [ owner; repo ] when validate_github_owner owner && validate_github_repo repo ->
    Ok (owner, repo)
  | [] | [ _ ] | [ _; _ ] | _ :: _ :: _ :: _ ->
    Error "GitHub repository must be a valid owner/repo slug"
;;

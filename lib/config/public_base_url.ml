(* A link's base is an http(s) origin of printable ASCII with a host, an
   optional valid port, and no userinfo, path, query, or fragment. A value
   outside this contract cannot form [<base>/play#<token>] or
   [<base>/accounts/invite#<token>] that a browser, a QR code, and the
   server's root-mounted routes agree on. The rule lives here, below the
   readers of the setting: the runtime.toml loader refuses by it, and a link
   and the check of a request's authority use the one reading. *)
type t =
  { text : string
  ; origin : Http_origin.t
  }

(* WHATWG special hosts ending in a number are IPv4, including shortened,
   octal and hexadecimal forms. A generic URI reg-name check does not perform
   these range checks: https://url.spec.whatwg.org/#concept-ipv4-parser . *)
let ipv4_number raw =
  let len = String.length raw in
  let radix, offset =
    if len >= 2 && Char.equal raw.[0] '0' then
      if Char.equal raw.[1] 'x' || Char.equal raw.[1] 'X' then 16, 2
      else 8, 1
    else 10, 0
  in
  let rec parse i value =
    if i = len then Some value
    else
      let digit = match raw.[i] with
        | '0' .. '9' as c -> Char.code c - Char.code '0'
        | 'a' .. 'f' as c -> Char.code c - Char.code 'a' + 10
        | 'A' .. 'F' as c -> Char.code c - Char.code 'A' + 10
        | _ -> radix
      in
      (* The IPv4 address space is 32 bits; reject before multiplication can
         overflow, even if the input has arbitrarily many digits. *)
      if digit >= radix || value > (0xffff_ffff - digit) / radix then None
      else parse (i + 1) (value * radix + digit)
  in
  if len = 0 then None else parse offset 0

let is_valid_numeric_host host =
  let parts = String.split_on_char '.' host in
  let reversed = match List.rev parts with
    | "" :: (_ :: _ as rest) -> rest
    | rest -> rest
  in
  match reversed with
  | [] -> false
  | last :: preceding ->
    let ends_in_number =
      (last <> "" && String.for_all (function '0' .. '9' -> true | _ -> false) last)
      || (String.length last >= 2 && Char.equal last.[0] '0'
          && (Char.equal last.[1] 'x' || Char.equal last.[1] 'X')
          && String.for_all (function '0' .. '9' | 'a' .. 'f' | 'A' .. 'F' -> true | _ -> false)
               (String.sub last 2 (String.length last - 2)))
    in
    if not ends_in_number then true
    else
      let count = List.length reversed in
      count <= 4
      && List.for_all (fun part -> match ipv4_number part with
          | Some number -> number <= 255
          | None -> false) preceding
      && (match ipv4_number last with
          | Some number -> number < (1 lsl (8 * (5 - count)))
          | None -> false)

let refusal =
  "expected an http(s) origin with a host and no user, path, query or fragment, such as \
   https://masc.example.com"

let schemes = [ "http://"; "https://" ]

(* [Http_origin] reads the whole text as a scheme and an authority, so no URI
   parser reads it again: one would take the trailing dot of
   "http://127.0.0.1." for a path, and the address at the start of
   "http://192.168.0.10.nip.io" for the host. A link needs more than an
   origin does: a scheme every reader knows, a port that can be dialled, and
   a host a browser takes. *)
let parse raw =
  let text = Host_address.trim_trailing_slashes (String.trim raw) in
  match Http_origin.parse text with
  | Ok ({ Http_origin.authority = { Http_origin.host; port }; scheme = _ } as origin)
    when List.exists (fun prefix -> String.starts_with ~prefix text) schemes
         && port <> Some 0
         && (not (String.contains host '%'))
         && (String.contains host ':' (* IPv6 *) || is_valid_numeric_host host) ->
    Ok { text; origin }
  | Ok (_ : Http_origin.t) | Error `Malformed -> Error refusal

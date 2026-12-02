(* See candle_config.mli. *)

type payout_policy = {
  grades : (Candle_grade.t * int * string) list;
  distribution : Candle_math.distribution;
  weight_max : int; deduction_rate : int; deduction_floor : int;
}

let grade_amount_milli policy grade =
  List.find_map (fun (candidate, amount, _) ->
    if candidate = grade then Some amount else None) policy.grades

type pricing_policy =
  | Fixed
  | Supply_scaled of
      { target_per_keeper_milli : int
      ; min_permille : int
      ; max_permille : int
      ; rounding : Candle_math.rounding
      }

type policy = {
  payout : payout_policy;
  prices : (Keeper_portrait_item.t * int) list;
  pricing : pricing_policy;
  half_life : Candle_decay.half_life;
}

let pricing policy = policy.pricing

let max_permille_limit = 10_000

let min_active_balance_milli = function
  | Fixed -> 1
  | Supply_scaled { target_per_keeper_milli; _ } ->
    Int.max 1 (target_per_keeper_milli / 10)
;;

type price = Unpriced | Priced of int
let price policy item =
  match List.assoc_opt item policy.prices with None -> Unpriced | Some amount -> Priced amount

let scale_price ~pricing ~total_supply_milli ~active_keepers ~base_price_milli =
  match pricing with
  | Fixed -> base_price_milli
  | Supply_scaled { target_per_keeper_milli; min_permille; max_permille; rounding } ->
    if active_keepers <= 0 || base_price_milli <= 0
    then base_price_milli
    else (
      let denom = Z.mul (Z.of_int active_keepers) (Z.of_int target_per_keeper_milli) in
      let raw_permille =
        Candle_math.round_div
          ~rounding
          (Z.mul total_supply_milli (Z.of_int 1000))
          denom
      in
      let eff_permille =
        Z.max (Z.of_int min_permille) (Z.min (Z.of_int max_permille) raw_permille)
      in
      let scaled =
        Z.max
          Z.one
          (Candle_math.round_div
             ~rounding
             (Z.mul (Z.of_int base_price_milli) eff_permille)
             (Z.of_int 1000))
      in
      if Z.fits_int scaled then Z.to_int scaled else max_int)
;;

let effective_price policy ~total_supply_milli ~active_keepers item =
  match price policy item with
  | Unpriced -> Unpriced
  | Priced base_price_milli ->
    Priced
      (scale_price
         ~pricing:policy.pricing
         ~total_supply_milli
         ~active_keepers
         ~base_price_milli)
;;

 type t =
  | Off
  | Enabled of policy
  | Disabled of { reason : string }

let table_fields = function
  | Otoml.TomlTable fields | Otoml.TomlInlineTable fields -> Some fields
  | Otoml.TomlString _ | Otoml.TomlInteger _ | Otoml.TomlFloat _ | Otoml.TomlBoolean _
  | Otoml.TomlOffsetDateTime _ | Otoml.TomlLocalDateTime _ | Otoml.TomlLocalDate _
  | Otoml.TomlLocalTime _ | Otoml.TomlArray _ | Otoml.TomlTableArray _ -> None
;;

open Result.Syntax

let exact_table context allowed value =
  match table_fields value with
  | None -> Error (context ^ " must be a table")
  | Some fields ->
    match List.find_opt (fun (key, _) -> not (List.mem key allowed)) fields with
    | Some (key, _) -> Error (context ^ " has unknown key " ^ key)
    | None -> Ok fields

let required context fields key =
  match List.assoc_opt key fields with
  | None -> Error (context ^ "." ^ key ^ " is required")
  | Some value -> Ok value

let integer context fields key low high =
  let* value = required context fields key in
  match value with
  | Otoml.TomlInteger n when n >= low && n <= high -> Ok n
  | Otoml.TomlInteger _ | Otoml.TomlString _ | Otoml.TomlFloat _
  | Otoml.TomlBoolean _ | Otoml.TomlOffsetDateTime _ | Otoml.TomlLocalDateTime _
  | Otoml.TomlLocalDate _ | Otoml.TomlLocalTime _ | Otoml.TomlArray _
  | Otoml.TomlTableArray _ | Otoml.TomlTable _ | Otoml.TomlInlineTable _ ->
    Error (Printf.sprintf "%s.%s must be an integer in %d..%d" context key low high)

let decode_string_choice context key choices = function
  | Otoml.TomlString value ->
    (match List.assoc_opt value choices with
     | Some policy -> Ok policy
     | None -> Error ("unknown " ^ context ^ "." ^ key ^ ": " ^ value))
  | Otoml.TomlInteger _ | Otoml.TomlFloat _ | Otoml.TomlBoolean _
  | Otoml.TomlOffsetDateTime _ | Otoml.TomlLocalDateTime _ | Otoml.TomlLocalDate _
  | Otoml.TomlLocalTime _ | Otoml.TomlArray _ | Otoml.TomlTableArray _
  | Otoml.TomlTable _ | Otoml.TomlInlineTable _ ->
    Error (context ^ "." ^ key ^ " must be a string")

let string_choice context fields key choices =
  let* value = required context fields key in
  decode_string_choice context key choices value

let string_choice_opt ~default context fields key choices =
  match List.assoc_opt key fields with
  | None -> Ok default
  | Some value -> decode_string_choice context key choices value

let payout_of_toml payout =
  let* fields = exact_table "payout"
      ["grades_milli"; "grade_criteria"; "weight_max"; "deduction_rate"; "deduction_floor";
       "share_rounding"; "remainder_tie_break"; "deduction_rounding"] payout in
  let* weight_max = integer "payout" fields "weight_max" 1 max_int in
  let* deduction_rate = integer "payout" fields "deduction_rate" 0 1000 in
  let* deduction_floor = integer "payout" fields "deduction_floor" 0 1000 in
  let choice key choices = string_choice "payout" fields key choices in
  let* share_rounding = choice "share_rounding"
      ["largest_remainder", Candle_math.Largest_remainder; "down", Candle_math.Down] in
  let* tie_break = choice "remainder_tie_break"
      ["name_ascending", Candle_math.Name_ascending; "name_descending", Candle_math.Name_descending] in
  let* deduction_rounding = choice "deduction_rounding"
      ["down", Candle_math.Floor; "up", Candle_math.Ceil] in
  let* raw_grades = required "payout" fields "grades_milli" in
  let* grades = match table_fields raw_grades with
    | Some (_ :: _ as grades) -> Ok grades
    | _ -> Error "payout.grades_milli must be a nonempty table" in
  let* raw_criteria = required "payout" fields "grade_criteria" in
  let names = List.map fst grades in
  let* criteria = exact_table "payout.grade_criteria" names raw_criteria in
  let* grades =
    let rec loop acc = function
      | [] -> Ok (List.rev acc)
      | (name, _) :: rest ->
        let* grade = match Candle_grade.of_string name with
          | Some grade -> Ok grade | None -> Error ("invalid grade identifier: " ^ name) in
        let* amount = integer "payout.grades_milli" grades name 0 max_int in
        let* criterion = required "payout.grade_criteria" criteria name in
        let* criterion = match criterion with
          | Otoml.TomlString text when String.trim text <> "" -> Ok text
          | Otoml.TomlString _ | Otoml.TomlInteger _ | Otoml.TomlFloat _ | Otoml.TomlBoolean _
          | Otoml.TomlOffsetDateTime _ | Otoml.TomlLocalDateTime _ | Otoml.TomlLocalDate _
          | Otoml.TomlLocalTime _ | Otoml.TomlArray _ | Otoml.TomlTableArray _
          | Otoml.TomlTable _ | Otoml.TomlInlineTable _ -> Error ("payout.grade_criteria." ^ name ^ " must be nonblank text") in
        loop ((grade, amount, criterion) :: acc) rest
    in
    loop [] grades
  in
  Ok {grades; distribution={Candle_math.share_rounding; tie_break; deduction_rounding};
      weight_max; deduction_rate; deduction_floor}

let pricing_of_toml pricing_table =
  let* fields =
    match table_fields pricing_table with
    | None -> Error "shop.pricing must be a table"
    | Some fields -> Ok fields
  in
  let* mode =
    string_choice
      "shop.pricing"
      fields
      "mode"
      [ "fixed", `Fixed; "supply_scaled", `Supply_scaled ]
  in
  match mode with
  | `Fixed ->
    let* _ = exact_table "shop.pricing" [ "mode" ] pricing_table in
    Ok Fixed
  | `Supply_scaled ->
    let* fields =
      exact_table
        "shop.pricing"
        [ "mode"; "target_per_keeper_milli"; "min_permille"; "max_permille"; "rounding" ]
        pricing_table
    in
    let* target_per_keeper_milli =
      integer "shop.pricing" fields "target_per_keeper_milli" 1 max_int
    in
    let* min_permille =
      integer "shop.pricing" fields "min_permille" 1 max_permille_limit
    in
    let* max_permille =
      integer "shop.pricing" fields "max_permille" min_permille max_permille_limit
    in
    let* rounding =
      string_choice_opt
        ~default:Candle_math.Floor
        "shop.pricing"
        fields
        "rounding"
        [ "down", Candle_math.Floor
        ; "floor", Candle_math.Floor
        ; "up", Candle_math.Ceil
        ; "ceil", Candle_math.Ceil
        ]
    in
    Ok (Supply_scaled { target_per_keeper_milli; min_permille; max_permille; rounding })

let price_table shop key catalog id =
  let context = "shop." ^ key in
  match List.assoc_opt key shop with
  | None -> Ok []
  | Some table ->
    let* fields = exact_table context (List.map id catalog) table in
    let rec read acc = function
      | [] -> Ok acc
      | entry :: rest ->
        let key = id entry in
        if List.mem_assoc key fields then
          let* amount = integer context fields key 0 max_int in
          read ((entry, amount) :: acc) rest
        else read acc rest
    in
    read [] catalog

let shop_of_toml shop =
  let module Item = Keeper_portrait_item in
  let* shop = exact_table "shop" ["prices_milli"; "slot_prices_milli"; "pricing"] shop in
  let* item_prices = price_table shop "prices_milli" Item.all Item.id in
  let* slot_prices = price_table shop "slot_prices_milli" Item.slots Item.slot_id in
  let prices = List.filter_map (fun item ->
    let amount = match List.assoc_opt item item_prices with
      | Some _ as explicit -> explicit
      | None -> List.assoc_opt (Item.slot item) slot_prices in
    Option.map (fun price -> item, price) amount) Item.all in
  let* pricing = match List.assoc_opt "pricing" shop with
    | None -> Ok Fixed
    | Some pricing_table -> pricing_of_toml pricing_table
  in
  Ok (prices, pricing)

let policy_of_toml toml =
  let* root = exact_table "candle.toml" ["payout"; "shop"; "half_life"] toml in
  let* raw_half_life = required "candle.toml" root "half_life" in
  let* half_life = match raw_half_life with
    | Otoml.TomlString "off" -> Ok Candle_decay.Off
    | Otoml.TomlInteger hours -> Candle_decay.half_life_of_hours hours
    | Otoml.TomlString _ | Otoml.TomlFloat _ | Otoml.TomlBoolean _
    | Otoml.TomlOffsetDateTime _ | Otoml.TomlLocalDateTime _ | Otoml.TomlLocalDate _
    | Otoml.TomlLocalTime _ | Otoml.TomlArray _ | Otoml.TomlTableArray _
    | Otoml.TomlTable _ | Otoml.TomlInlineTable _ ->
      Error "candle.toml.half_life must be off or positive integer hours" in
  let* payout = required "candle.toml" root "payout" in
  let* payout = payout_of_toml payout in
  let* prices, pricing = match List.assoc_opt "shop" root with
    | None -> Ok ([], Fixed)
    | Some shop -> shop_of_toml shop in
  Ok {payout;prices;pricing;half_life}

let of_toml_string text =
  match Otoml.Parser.from_string_result text with
  | Error message -> Disabled { reason = "candle.toml is not valid TOML: " ^ message }
  | Ok toml ->
    match policy_of_toml toml with
    | Ok policy -> Enabled policy
    | Error reason -> Disabled { reason }
;;

let could_not_be_examined error =
  Disabled
    { reason =
        Printf.sprintf "candle.toml could not be examined: %s" (Unix.error_message error)
    }
;;

(* [Sys.file_exists] answers false for every failed stat, not only for a file
   that is not there, so an enabled Candle would turn off without a word when
   the config directory stopped being searchable. Only ENOENT is absence. [stat]
   follows a link, so a link to a file that is gone also ends in ENOENT. The
   link is there, and the operator wrote it, so that is not absence either. *)
type config_file_stamp =
  { st_dev : int
  ; st_ino : int
  ; st_size : int
  ; st_mtime : float
  ; st_ctime : float
  ; st_perm : int
  ; st_uid : int
  ; st_gid : int
  }

let config_stamp_of_stats (st : Unix.stats) : config_file_stamp =
  { st_dev = st.st_dev
  ; st_ino = st.st_ino
  ; st_size = st.st_size
  ; st_mtime = st.st_mtime
  ; st_ctime = st.st_ctime
  ; st_perm = st.st_perm
  ; st_uid = st.st_uid
  ; st_gid = st.st_gid
  }

let config_stamp_equal (a : config_file_stamp) (b : config_file_stamp) =
  a.st_dev = b.st_dev
  && a.st_ino = b.st_ino
  && a.st_size = b.st_size
  && Float.equal a.st_mtime b.st_mtime
  && Float.equal a.st_ctime b.st_ctime
  && a.st_perm = b.st_perm
  && a.st_uid = b.st_uid
  && a.st_gid = b.st_gid

let config_stamp_safe_to_cache (s : config_file_stamp) now =
  now -. s.st_mtime >= 0.05 && now -. s.st_ctime >= 0.05

let config_cache_mu = Stdlib.Mutex.create ()
let config_cache : (string, config_file_stamp * t) Hashtbl.t = Hashtbl.create 8
let config_cache_max = 64

let load_file ~path =
  match Unix.stat path with
  | exception Unix.Unix_error (Unix.ENOENT, _, _) ->
    Stdlib.Mutex.protect config_cache_mu (fun () -> Hashtbl.remove config_cache path);
    (match Unix.lstat path with
     | exception Unix.Unix_error (Unix.ENOENT, _, _) -> Off
     | exception Unix.Unix_error (error, _, _) -> could_not_be_examined error
     | (_ : Unix.stats) ->
       Disabled { reason = "candle.toml is a link to a file that does not exist" })
  | exception Unix.Unix_error (error, _, _) -> could_not_be_examined error
  | { Unix.st_kind = Unix.S_REG; _ } as st ->
    let stamp = config_stamp_of_stats st in
    let now = Unix.gettimeofday () in
    let cached =
      if config_stamp_safe_to_cache stamp now then
        Stdlib.Mutex.protect config_cache_mu (fun () ->
          match Hashtbl.find_opt config_cache path with
          | Some (cached_stamp, value) when config_stamp_equal cached_stamp stamp ->
            Some value
          | Some _ | None -> None)
      else None
    in
    (match cached with
     | Some value -> value
     | None ->
       (match In_channel.with_open_bin path In_channel.input_all with
        | text ->
          let value = of_toml_string text in
          (match Unix.stat path with
           | { Unix.st_kind = Unix.S_REG; _ } as st2 ->
             let stamp2 = config_stamp_of_stats st2 in
             if config_stamp_safe_to_cache stamp now
                && config_stamp_equal stamp stamp2
                && config_stamp_safe_to_cache stamp2 (Unix.gettimeofday ())
             then
               Stdlib.Mutex.protect config_cache_mu (fun () ->
                 if Hashtbl.length config_cache >= config_cache_max
                    && not (Hashtbl.mem config_cache path)
                 then Hashtbl.clear config_cache;
                 Hashtbl.replace config_cache path (stamp2, value))
           | { Unix.st_kind =
                 Unix.S_DIR | Unix.S_CHR | Unix.S_BLK | Unix.S_LNK | Unix.S_FIFO | Unix.S_SOCK
             ; _
             } -> ()
           | exception Unix.Unix_error _ -> ());
          value
        | exception Sys_error detail ->
          Disabled { reason = Printf.sprintf "candle.toml could not be read: %s" detail }))
  | { Unix.st_kind =
        Unix.S_DIR | Unix.S_CHR | Unix.S_BLK | Unix.S_LNK | Unix.S_FIFO | Unix.S_SOCK
    ; _
    } ->
    (* Opening a FIFO waits for a writer, and reading a device may never end.
       Either one would hold up everything that asked. *)
    Disabled { reason = "candle.toml could not be read: it is not a regular file" }
;;

let load ~base_path =
  load_file ~path:(Config_dir_resolver.candle_toml_path_for_base_path ~base_path)
;;

let to_string = function
  | Off -> "candle off (no candle.toml)"
  | Enabled _ -> "candle enabled"
  | Disabled { reason } -> Printf.sprintf "candle disabled: %s" reason
;;

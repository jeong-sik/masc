type t =
  | Promoted of { key : string }
  | Override_exists of { key : string }
  | Not_promotable of { reason : string }

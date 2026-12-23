type t =
  | Off
  | Disabled of { reason : string }
  | Ready of Candle_balance.supply

let to_json = function
  | Off -> `Assoc ["status", `String "off"]
  | Disabled {reason} -> `Assoc ["status", `String "disabled"; "reason", `String reason]
  | Ready supply ->
    `Assoc ["status", `String "ready";
      "issued_milli", `String supply.issued_milli;
      "burned_milli", `String supply.burned_milli;
      "circulating_milli", `String supply.circulating_milli]


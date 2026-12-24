(** The appraiser adapter names an attempt with [named_by], asks through
    [judge], and reads an attempt that no model slot answered with
    [without_an_answer]. The payout worker keeps what [woken] and [after_call]
    say. The ledger reads the rows of a Goal with [stands], and [may_owe] and
    [closes] admit the next one. [worked_out] says what a payment pays, and
    [receipt_flaw] checks it on its own. A number of attempts becomes an OCaml
    [int]. Money stays in Rocq's own [Z]: an [int] could wrap in a product.
    Disabling Extraction Optimize keeps every constructor named in each match. *)

From Stdlib Require Import ExtrOcamlBasic.
From MascCandlePayout Require Import CandlePayoutLaws.

Extract Inductive nat => int [ "0" "Stdlib.Int.succ" ] "(fun z s n -> if n <= 0 then z () else s (n - 1))".

Unset Extraction Optimize.
Set Extraction Output Directory ".".
Extraction Language OCaml.
Extraction "candle_payout_laws.ml" named_by without_an_answer judge woken after_call stands may_owe closes worked_out receipt_flaw.

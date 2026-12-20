open Alcotest

let test_elapsed_duration_ms_rounds_positive_sub_ms_to_one () =
  check int "positive sub-ms" 1 (Keeper_timing.integer_ms 0.4)

let test_elapsed_duration_ms_preserves_integral_floor () =
  check int "whole milliseconds" 12 (Keeper_timing.integer_ms 12.9)

let test_elapsed_duration_ms_keeps_non_positive_zero () =
  check int "zero" 0 (Keeper_timing.integer_ms 0.);
  check int "negative" 0 (Keeper_timing.integer_ms (-1.))

let test_elapsed_duration_ms_rejects_non_finite () =
  check int "infinite interval" 0 (Keeper_timing.integer_ms infinity);
  check int "nan interval" 0 (Keeper_timing.integer_ms nan)

let test_elapsed_duration_ms_clamps_overflow () =
  check int "oversized finite interval" max_int (Keeper_timing.integer_ms max_float)

let () =
  run "Keeper_timing"
    [
      ( "duration_ms",
        [
          test_case "positive sub-ms intervals round up" `Quick
            test_elapsed_duration_ms_rounds_positive_sub_ms_to_one;
          test_case "larger intervals use integer floor" `Quick
            test_elapsed_duration_ms_preserves_integral_floor;
          test_case "non-positive intervals stay zero" `Quick
            test_elapsed_duration_ms_keeps_non_positive_zero;
          test_case "non-finite intervals stay zero" `Quick
            test_elapsed_duration_ms_rejects_non_finite;
          test_case "oversized intervals clamp to max_int" `Quick
            test_elapsed_duration_ms_clamps_overflow;
        ] );
    ]

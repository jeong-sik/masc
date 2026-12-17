; The JSON line masc-radio-decide reads and answers (lib/radio_clock_wire),
; over states written by hand.

(test
 (name test_radio_clock_wire)
 (modules test_radio_clock_wire)
 (libraries alcotest yojson masc.radio_clock_laws masc.radio_clock_wire))

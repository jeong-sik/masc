; The JSON line masc-radio-decide reads and answers (lib/radio_clock_wire),
; over states written by hand, and the program itself over a few lines.

(test
 (name test_radio_clock_wire)
 (modules test_radio_clock_wire)
 (deps ../bin/masc_radio_decide.exe)
 (libraries alcotest unix yojson masc.radio_clock_wire))

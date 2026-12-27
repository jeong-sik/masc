; The JSON line masc-radio-decide reads and answers (lib/radio_clock_wire),
; over states written by hand, and the program itself over a few lines. The
; radio worker's addons/radio/clock_model.py must name the same keys and values.

(test
 (name test_radio_clock_wire)
 (modules test_radio_clock_wire radio_clock_log_cases)
 (deps ../bin/masc_radio_decide.exe ../addons/radio/clock_model.py radio_clock_packets.py)
 (libraries alcotest unix yojson masc.radio_clock_wire masc.radio_clock_laws masc.radio_clock_report masc.radio_source))

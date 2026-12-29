# What ProveVariants.ps1 has to report, as each of these expects what isn't so. TestProve.ps1 gives it this file.

check_right_program() {
    fails macros 'a program with nothing wrong' anything
}

check_other_reason() {
    edit macros/src/main.rt 'u8::MAX / 25' 'u8::MAX / 23'
    fails macros 'a constant with another value' 'a reason that no error gives'
}

check_wrong_program() {
    edit macros/src/main.rt 'u8::MAX / 25' 'u8::MAX / 23'
    proves macros 'a constant with another value'
}

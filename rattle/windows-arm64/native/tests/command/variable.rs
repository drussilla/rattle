//! Prints a variable of the build, whose backslashes have to stay.

fn main() {
    println!("{}", env!("PLACE"));
}

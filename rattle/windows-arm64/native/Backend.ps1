# The ARM64 back end: upstream's quick one in a copy, with an allocator, an emitter and
# an encoder of its own. Needs Library.ps1 and stage0/BootstrapSources.ps1.

# Returns the root of each crate, and the crates that it uses, by its label.
function New-WindowsBackend([string]$Destination) {
    $upstream = [IO.Path]::GetFullPath("$PSScriptRoot/../../compiler/backend")
    $files = [ordered]@{}
    # What only encodes or allocates for x86-64 is left out.
    $dropped = '^(allocate|emit|encode)\.rt$|^allocate/advice\.rt$|^emit/(?!turns\.rt)|^encode/(control|finish|floats|vectors|words)\.rt$'
    foreach ($it in (Read-Sources "$upstream/codegen/quick/src").GetEnumerator()) {
        if ($it.Key -cnotmatch $dropped) { $files["flat/$($it.Key)"] = $it.Value }
    }
    # What says how calls pass values and what statics hold is the same here.
    foreach ($it in (Read-Sources "$upstream/codegen/baseline/src").GetEnumerator()) {
        if ($it.Key -cmatch '^(signature|statics|place/run|statement/keys|statics/(rows|strings|tables|writing))\.rt$') { $files["x64_backend/$($it.Key)"] = $it.Value }
    }
    foreach ($it in (Read-Sources "$upstream/passes/quick-specialize/src").GetEnumerator()) { $files["specializer/$($it.Key)"] = $it.Value }
    foreach ($it in (Read-Sources "$upstream/codegen/quick/ir/src").GetEnumerator()) { $files["ir/$($it.Key)"] = $it.Value }
    # Upstream's generator of programs is for a test. What builds and checks them for Linux is left out.
    foreach ($it in (Read-Sources "$upstream/codegen/baseline/tests/programs/src").GetEnumerator()) {
        if ($it.Key -cnotmatch '^(build|check)\.rt$') { $files["generator/$($it.Key)"] = $it.Value }
    }
    foreach ($it in (Read-Sources "$PSScriptRoot/backend").GetEnumerator()) {
        if ($files.Contains($it.Key)) { throw "Both have $($it.Key)." }
        $files[$it.Key] = $it.Value
    }
    Write-Copy $Destination $files $PSCommandPath {
        Edit-Registers "$Destination/ir/lib.rt"
        Edit-Flat "$Destination/flat"
        Edit-Statics "$Destination/x64_backend"
        Edit-Specializer "$Destination/specializer"
        Edit-Generator "$Destination/generator/lib.rt"
    }

    $codegen = 'compiler/backend/codegen'
    $passes = 'compiler/backend/passes'
    [pscustomobject]@{
        Roots = @{
            "${codegen}/quick/ir:flat_ir" = "$Destination/ir/lib.rt"
            'windows/encoder' = "$Destination/flat/encoder.rt"
            'windows/image' = "$Destination/image/lib.rt"
            "${passes}/quick-specialize:specializer" = "$Destination/specializer/lib.rt"
            'windows/flat' = "$Destination/flat/lib.rt"
            'windows/tables' = "$Destination/tables/lib.rt"
            'windows/x64_backend' = "$Destination/x64_backend/lib.rt"
            'windows/mid' = "$Destination/mid/lib.rt"
            'windows/program' = "$Destination/program/lib.rt"
            'windows/generator' = "$Destination/generator/lib.rt"
        }
        # Only what their code uses, without what is for proofs or for x86-64.
        Dependencies = @{
            'windows/program' = @('windows/flat',"${codegen}/quick/ir:flat_ir",'windows/image','windows/tables','windows/x64_backend',
                "${passes}/quick-specialize:specializer",$codegen,'compiler/backend/abi/ffi/foreign','compiler/backend/abi/layout','compiler/backend/object',
                'compiler/base','compiler/limits','compiler/mir','library/std')
            'windows/flat' = @("${codegen}/quick/ir:flat_ir","${passes}/quick-specialize:specializer",'windows/tables',
                'windows/x64_backend','windows/mid','compiler/backend/abi/layout','compiler/backend/fallback','compiler/backend/object',
                'compiler/backend/x86/machine','compiler/base','compiler/base/slices:base_slices','compiler/base/stack','compiler/base/walk','compiler/limits','compiler/mir','library/std')
            'windows/tables' = @('compiler/backend/object','compiler/base','compiler/mir','library/std')
            'windows/x64_backend' = @('windows/tables','compiler/backend/abi/layout','compiler/backend/object','compiler/base',
                'compiler/base/stack','compiler/limits','compiler/mir','library/std')
            'windows/mid' = @('library/std')
            'windows/generator' = @('compiler/base','compiler/interpreter','compiler/limits','compiler/mir','library/std')
            'windows/image' = @('library/std')
            "${codegen}/quick/ir:flat_ir" = @('library/std')
            'windows/encoder' = @("${codegen}/quick/ir:flat_ir","${passes}/quick-specialize:specializer",
                'compiler/backend/object','compiler/limits','library/std')
            "${passes}/quick-specialize:specializer" = @($codegen,"${passes}/common/resume","${passes}/statics/pass:static_loads",
                'compiler/backend/abi/layout','compiler/backend/bodies:mir_library','compiler/backend/fallback','compiler/base',
                'compiler/base/slices:base_slices','compiler/base/stack','compiler/base/walk','compiler/lemmas/goals:goal_lemmas',
                'compiler/lemmas/std:std_lemmas','compiler/limits','compiler/mir','library/std')
            "${passes}/common/resume" = @('compiler/base','compiler/base/stack','compiler/lemmas/goals:goal_lemmas','compiler/limits',
                'compiler/mir','library/std')
            "${passes}/statics/pass:static_loads" = @($codegen,'compiler/base','compiler/lemmas/goals:goal_lemmas',
                'compiler/lemmas/std:std_lemmas','compiler/mir','compiler/pool','library/std')
        }
    }
}

# Words are x0 to x30 and sp, and floats are v0 to v31. The names stay, for what each
# register does: results come in RAX, RDX, RCX and RSI, R11 has the address of a large
# one, and R10 has a pointer to call.
function Edit-Registers([string]$File) {
    $numbers = [ordered]@{ RAX=0, 0; RCX=1, 2; RDX=2, 1; RSP=4, 31; RSI=6, 3; R10=10, 9; R11=11, 8
        XMM0=16, 32; XMM14=30, 62; XMM15=31, 63; ON_STACK=32, 64 }
    foreach ($name in $numbers.Keys) {
        $old, $new = $numbers[$name]
        Edit-Text $File "pub const ${name}: u8 = $old;" "pub const ${name}: u8 = $new;"
    }
    Edit-Text $File "pub const RDI: u8 = 7;`n" ''
}

# Replaces a text everywhere, if it is there so many times.
function Edit-Each([string]$File, [int]$Count, [string]$Old, [string]$New) {
    $text = [IO.File]::ReadAllText($File)
    $found = ($text.Length - $text.Replace($Old, '').Length) / $Old.Length
    if ($found -ne $Count) { throw "$File has $Old $found times, not $Count." }
    [IO.File]::WriteAllText($File, $text.Replace($Old, $New))
}

# The convention of calls, and what has a routine of its own on Linux.
function Edit-Flat([string]$Flat) {
    # Eight words are in registers instead of six, and the numbers of those are in order.
    Edit-Text "$Flat/calls.rt" '} else if self.words < 6 {' '} else if self.words < 8 {'
    Edit-Text "$Flat/calls.rt" '    (shifted_down(0x98_1267, index.wrapping_mul(4)) % 16) as u8' '    index'
    Edit-Text "$Flat/calls/wide.rt" "        4 => 7,`n        5 => 8,`n        _ => 9," "        4 => 4,`n        5 => 5,`n        _ => 6,"
    Edit-Each "$Flat/scalars/intrinsics.rt" 7 '[Value; 6]' '[Value; 8]'
    Edit-Text "$Flat/scalars/intrinsics.rt" '([ANY; 6], l.arguments.len())' '([ANY; 8], l.arguments.len())'
    Edit-Text "$Flat/scalars/intrinsics.rt" 'index >= 6' 'index >= 8'
    Edit-Text "$Flat/scalars/retrying.rt" '[Value; 6]' '[Value; 8]'
    # No other generator takes over for a fence.
    Edit-Text "$Flat/scalars/intrinsics.rt" "        Intrinsic::Offset =>" @'
        Intrinsic::Fence => {
            l.b.push(marker(Kind::Barrier, crate::encode::control::FENCES, 0));
            ANY
        }
        Intrinsic::Offset =>
'@
    # The message of an abort says which kind it is.
    Edit-Text "$Flat/calls.rt" @'
    match kind {
        AbortKind::UserAbort => Runtime::Panic,
        _ => Runtime::Overflow,
    }
'@ '    Runtime::Table(kind as u8)'
    # The slots are constants.
    Edit-Text "$Flat/calls/lookups.rt" @'
    let slots = scalars::symbol(l, Symbol::Shortcut(id), 0);
    let ready = cache_word(l, slots, 0);
    let done = if_equal(l, ready, 0);
    let recipe = scalars::symbol(l, Symbol::Recipe(id), 0);
    calls::routine(l, Routine::Start.symbol(), &[recipe, slots], RARELY);
    l.b.bind(done);

'@ ''
    Edit-Text "$Flat/calls.rt" "mod renewing;`n" "mod renewing;`nmod thunks;`n"
    # A comparison and its jump may be one instruction.
    Edit-Text "$Flat/emit/turns.rt" 'use crate::emit::places::{lend, life, place};' 'use crate::emit::places::{lend, life};'
    Edit-Text "$Flat/emit/turns.rt" 'use crate::emit::{Emitter, binds, compare, is_silent};' 'use crate::emit::{Emitter, binds, branch, is_silent};'
    Edit-Text "$Flat/emit/turns.rt" @'
    let (first, second) = (place(e, op.a), place(e, op.b));
    compare(e.out, e.b, op, first, second);
    e.out.jump(condition, label);
'@ '    branch(e, op, condition, label);'
    # A test calls the emitter for one operation at a time.
    foreach ($name in 'emit','encode') { Edit-Text "$Flat/lib.rt" "`nmod ${name};`n" "`npub mod ${name};`n" }
    # The processor can't divide two words by one.
    Edit-Text "$Flat/scalars/steps.rt" @'
    b.push(Op {
        c: above,
        ..op(Kind::DivideLong, 8, 0, 8, low, by)
    })
'@ @'
    for (index, word) in [above, low, by].into_iter().enumerate() {
        b.push(op(Kind::Outgoing, 8, index as u8, 8, word, ANY));
    }
    let routine = b.name(object::Symbol::Runtime(tables::DIVIDE_LONG));
    b.push(marker(Kind::Call, routine, 0));
    b.push(op(Kind::Incoming, 8, RAX, 8, ANY, ANY))
'@
    # Generic code is never shared, so a call of a generic function is one of an instance by its descriptor.
    Edit-Text "$Flat/from_mir/callees.rt" 'Callee::Function(id, site(r, id, arguments))' 'Callee::Descriptor(site(r, id, arguments))'
    Edit-Text "$Flat/reached.rt" 'it has no code for a use of a witness or of a type''s size' 'it upcasts a `dyn`, or moves out of one with `self: Box<Self>`, which this back end can''t'
    # The emitter says if it has no code for something.
    Edit-Text "$Flat/reached.rt" "`"its code is too large`"" "`"it has an operation that this back end lacks, or its code is too large`""
    Edit-Text "$Flat/lib.rt" "            oldest: 0,`n" "            oldest: 0,`n            is_lacking: false,`n"
    Edit-Text "$Flat/lib.rt" "        let written = emitter.out.finish();`n" @'
        let written = if emitter.is_lacking { None } else { emitter.out.finish() };

'@
}

# A static's tables are constants too, so this has no code that fills them.
function Edit-Statics([string]$Crate) {
    Edit-Text "$Crate/statics.rt" "pub mod main_thunk;`n" ''
    foreach ($file in 'statics.rt','statics/tables.rt') { Edit-Text "$Crate/$file" 'use recipes::Slots;' 'use crate::Slots;' }
}

# Lets the driver ask for what tables hold.
function Edit-Specializer([string]$Crate) {
    Edit-Text "$Crate/session.rt" "mod run;`n" "mod closed;`nmod run;`n"
    Edit-Text "$Crate/session.rt" "pub use written::Written;`n" "pub use closed::Members;`npub use written::Written;`n"
    Edit-Text "$Crate/terms.rt" "mod make;`n" "mod make;`npub(crate) mod members;`n"
    Edit-Text "$Crate/lib.rt" 'pub use session::{Idle, Reason, Session, Written, causes};' 'pub use session::{Idle, Members, Reason, Session, Written, causes};'
}

function Edit-Generator([string]$File) {
    Edit-Text $File "mod build;`nmod check;`n" ''
    Edit-Text $File "mod vectors;`n" "mod vectors;`nmod windows;`n"
    Edit-Text $File "pub use build::{Backend, Unbuilt, executable};`npub use check::{Sample, descent, interpret, is_tested, orderings, samples, save};`n" ''
    Edit-Text $File "pub use scopes::FIRST_SCOPE_SEED;`n" "pub use scopes::FIRST_SCOPE_SEED;`npub use windows::{expected, for_windows};`n"
}

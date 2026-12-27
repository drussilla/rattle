//! LLVM global initializers are data, never source text or executable code.
use super::*;

pub(super) fn scalar(t: Ty, lo: usize, hi: usize) -> Result<Value> {
    let bits = (hi as u128) << 64 | lo as u128;
    let value = match t {
        Unit | Ptr if bits == 0 => "zeroinitializer".into(),
        Int(..) | Bool if t.width()? == 128 || bits < (1u128 << t.width()?) => bits.to_string(),
        _ => return Err(format!("invalid constant {t} {bits}")),
    };
    Ok(Value(t, value))
}

/// An initializer with the type that it is written in. For an enum that is the type of
/// its variant, and what holds one spells out its own fields. The layout is the same.
pub(super) struct Data(String, String);
impl fmt::Display for Data {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(f, "{} {}", self.0, self.1)
    }
}
impl From<Value> for Data {
    fn from(it: Value) -> Self {
        Data(it.0.to_string(), it.1)
    }
}
// The declared type if every part has its declared type.
fn joined(ty: &Ty, declared: &[Ty], parts: Vec<Data>) -> Data {
    let is_plain = declared.iter().zip(&parts).all(|(t, it)| it.0 == t.to_string());
    let text = parts.iter().map(Data::to_string).collect::<Vec<_>>().join(", ");
    if is_plain {
        let (open, close) = if matches!(ty, Array(..)) { ("[", "]") } else { ("{ ", " }") };
        return Data(ty.to_string(), format!("{open}{text}{close}"));
    }
    let types = parts.into_iter().map(|it| it.0).collect::<Vec<_>>().join(", ");
    Data(format!("{{ {types} }}"), format!("{{ {text} }}"))
}

impl Module {
    pub(super) fn static_pointer(&self, id: usize, offset: usize) -> Result<Value> {
        require!(self.statics.contains_key(&id), "unknown static {id}");
        let ptr = if offset == 0 {
            format!("@g{id}")
        } else {
            format!("getelementptr (i8, ptr @g{id}, i64 {offset})")
        };
        Ok(Value(Ptr, ptr))
    }
}

impl Reader<'_> {
    pub(super) fn initializer(&mut self, module: &Module, expected: &Ty) -> Result<Data> {
        let Op(kind, n, m) = self.next()?;
        if kind == "static_pointer" {
            expected.check(&Ptr)?;
            return Ok(module.static_pointer(n, m)?.into());
        }
        let ty = self.ty()?;
        ty.check(expected)?;
        Ok(match (kind, &ty) {
            ("constant", _) => scalar(ty, n, m)?.into(),
            ("repeated", Array(count, elem)) if *count == n => {
                let value = self.initializer(module, elem)?;
                if value.1 == "0" || value.1 == "zeroinitializer" {
                    Data(ty.to_string(), "zeroinitializer".to_owned())
                } else {
                    // A tiny source-level repeat can expand into a huge text
                    // initializer. Refuse it before allocating that string.
                    let item = value.to_string();
                    require!(
                        n <= (64 << 20) / (item.len() + 2),
                        "static initializer exceeds 64 MiB"
                    );
                    Data(format!("[{n} x {}]", value.0), format!("[{}]", vec![item; n].join(", ")))
                }
            }
            ("aggregate", Array(count, elem)) if n == 0 => {
                let mut fields = vec![];
                for _ in 0..*count {
                    fields.push(self.initializer(module, elem)?);
                }
                self.expect("end_fields")?;
                joined(&ty, &vec![(**elem).clone(); *count], fields)
            }
            ("aggregate", Named(id)) => {
                let variants = module
                    .structs
                    .get(id)
                    .ok_or("unknown static aggregate type")?;
                require!(n < variants.len(), "invalid static variant {n}");
                let mut fields = vec![];
                for field in &variants[n] {
                    fields.push(self.initializer(module, field)?);
                }
                self.expect("end_fields")?;
                if !module.is_enum(&ty) {
                    return Ok(joined(&ty, &variants[n], fields));
                }
                let (size, align) = module.measure(&ty)?;
                let rest = size - module.extent(4, &variants[n])?.0;
                let mut parts = vec![
                    Data(format!("[0 x i{}]", align * 8), "zeroinitializer".to_owned()),
                    Data("i32".to_owned(), n.to_string()),
                ];
                parts.extend(fields);
                parts.push(Data(format!("[{rest} x i8]"), "zeroinitializer".to_owned()));
                let types = parts.iter().map(|it| it.0.clone()).collect::<Vec<_>>().join(", ");
                let text = parts.iter().map(Data::to_string).collect::<Vec<_>>().join(", ");
                Data(format!("{{ {types} }}"), format!("{{ {text} }}"))
            }
            _ => return Err(format!("invalid {kind} initializer for {ty}")),
        })
    }
}

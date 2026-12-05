import Base

type Field is Data:
  Field{name: String, number: U32, kind: U32, target: String, repeated: Bool, optional: Bool, oneof: Maybe<&2, U32>, packed: Bool, json_name: String}

type Message is Data:
  Message{name: String, fields: List<&2, Field>, oneofs: List<&2, String>, map_entry: Bool}

type EnumValue is Data:
  EnumValue{name: String, number: U32}

type Enum is Data:
  Enum{name: String, values: List<&2, EnumValue>}

type Method is Data:
  Method{name: String, input: String, output: String, client_stream: Bool, server_stream: Bool}

type Service is Data:
  Service{name: String, methods: List<&2, Method>}

def push_list_go(xs: List<&2, String>, acc: String) -> String:
  match xs:
    case Nil{}: String.reverse(acc)
    case Con{s, t}: push_list_go(t, String.reverse.go(s, acc))

def cat(xs: List<&2, String>) -> String:
  push_list_go(xs, "")

def ident_char(code: U32, acc: String) -> String:
  match code:
    case 95: SCon{'0', SCon{'_', acc}}
    case 46: SCon{'_', acc}
    case n: SCon{Chr{n}, acc}

def ident_go(s: String, acc: String) -> String:
  match s:
    case SNil{}: String.reverse(acc)
    case SCon{Chr{code}, t}: ident_go(t, ident_char(code, acc))

def ident(s: String) -> String:
  ident_go(s, "")

def name(absolute: String) -> String:
  "PB_" ++ ident_go(String.drop(absolute, 1n), "")

def camel_char(+c: U32, cap: Bool) -> U32:
  is_low = U32.is_ge(c, 97) && U32.is_le(c, 122)
  Bool.pick(U32, cap && is_low, U32.sub(c, 32), c)

def camel_case_go(s: String, cap: Bool, acc: String) -> String:
  match s:
    case SNil{}: String.reverse(acc)
    case SCon{'_', t}: camel_case_go(t, True{}, acc)
    case SCon{Chr{c}, t}: camel_case_go(t, False{}, SCon{Chr{camel_char(c, cap)}, acc})

def camel_case(s: String) -> String:
  camel_case_go(s, False{}, "")

# The plugin stream includes binary descriptors and, on recent protoc, a
# second copy of requested descriptors carrying source-retention options.
import Base
import bend-kit-bytes@0.3.3.1/bytes.bend as B
import bend-kit-protobuf@0.2.2.0/protobuf.bend as P
import ./runtime.bend as R
import ./descriptor_wire.bend as W

def request_field(n: U32) -> Bool:
  match n:
    case 1: True{}
    case 2: True{}
    case 15: True{}
    case _: False{}

def parsed(r: Maybe<&2, W.Doc>) -> IO(W.Doc):
  match r:
    case None{}: IO.die(W.Doc, 1, "Malformed CodeGeneratorRequest")
    case Some{fields}: IO.pure(W.Doc, fields)

# Every non-final read fills 65,536 bytes (16,384 words), so every chunk begins
# on a word boundary. Blit words once into a single destination array in O(N).
def blit_words(outer: Nat, inner: Nat, last: Bool, left: U32, read: Array<U32> & U32, dst: Array<U32>, +s: U32, +d: U32) -> Array<U32>:
  match outer inner:
    case 0n 0n: dst
    case 1n+o 0n: blit_words(o, 256n, last, left, read, dst, s, d)
    case o 1n+i:
      match last:
        case True{}:
          (_, w) = read
          Array.set(U32, dst, d, w)
        case False{}:
          (src, w) = read
          +ns = U32.add(s, 1)
          +next_left = U32.sub(left, 1)
          blit_words(o, i, U32.is_eq(next_left, 1), next_left, Array.get(U32, src, ns), Array.set(U32, dst, d, w), ns, U32.add(d, 1))

def blit_chunks(chunks: List<&1, B.Bytes>, dst: Array<U32>, +word_off: U32) -> Array<U32>:
  match chunks:
    case Nil{}: dst
    case Con{B.Bytes{0, _}, rest}: blit_chunks(rest, dst, word_off)
    case Con{B.Bytes{len, src}, rest}:
      +words = U32.shrn(U32.add(len, 3), 2n)
      next_dst = blit_words(64n, 256n, U32.is_eq(words, 1), words, Array.get(U32, src, 0), dst, 0, word_off)
      blit_chunks(rest, next_dst, U32.add(word_off, words))

def concat_chunks(chunks_rev: List<&1, B.Bytes>, +total: U32) -> B.Bytes:
  match chunks_rev:
    case Nil{}: B.new(0)
    case Con{single, Nil{}}: single
    case xs: B.Bytes{total, blit_chunks(List.reverse(&1, B.Bytes, xs), B.alloc(total), 0)}

def finish(f: File, chunks_rev: List<&1, B.Bytes>, total: U32) -> IO(W.Doc):
  do IO<W.Doc>:
    File.close(f)
    parsed(W.select_decoded(~request_field, P.decode(concat_chunks(chunks_rev, total), 67108864, 100n)))

def received(r: File & Result<&1, &1, U32 & String, List<&2, U32>>, use: File -> B.Bytes -> IO(W.Doc)) -> IO(W.Doc):
  (f, result) = r
  do IO<W.Doc>:
    bytes : List<&2, U32> <- IO.pass(List<&2, U32>, result)
    use(f, R.to_buffer(bytes))

def block(f: File, size: U32, use: File -> B.Bytes -> IO(W.Doc)) -> IO(W.Doc):
  do IO<W.Doc>:
    r : File & Result<&1, &1, U32 & String, List<&2, U32>> <- File.read_bytes(f, size)
    received(r, use)

def at_limit(f: File, chunks_rev: List<&1, B.Bytes>, total: U32, extra: B.Bytes) -> IO(W.Doc):
  match extra:
    case B.Bytes{0, _}: finish(f, chunks_rev, total)
    case _:
      do IO<W.Doc>:
        File.close(f)
        IO.die(W.Doc, 1, "CodeGeneratorRequest exceeds 64 MiB")

def append_block(f: File, chunks_rev: List<&1, B.Bytes>, total: U32, bytes: B.Bytes,
  more: File -> List<&1, B.Bytes> -> U32 -> IO(W.Doc)) -> IO(W.Doc):
  match bytes:
    case B.Bytes{65536, data}: more(f, Con{B.Bytes{65536, data}, chunks_rev}, U32.add(total, 65536))
    case B.Bytes{0, _}: finish(f, chunks_rev, total)
    case B.Bytes{+len, data}: finish(f, Con{B.Bytes{len, data}, chunks_rev}, U32.add(total, len))

# File.read_bytes fills each block or reaches EOF. Pack blocks immediately
# so the byte list from one read can be freed before starting the next.
def read_blocks(blocks: Nat, f: File, chunks_rev: List<&1, B.Bytes>, total: U32) -> IO(W.Doc):
  match blocks:
    case 0n: block(f, 1, next => extra => at_limit(next, chunks_rev, total, extra))
    case 1n+p:
      block(f, 65536, next => bytes => append_block(next, chunks_rev, total, bytes,
        file => cs => tot => read_blocks(p, file, cs, tot)))

def read() -> IO(W.Doc):
  do IO<W.Doc>:
    f : File <- IO.try(File, File.open("/dev/stdin", "r"))
    read_blocks(1024n, f, Nil{}, 0)

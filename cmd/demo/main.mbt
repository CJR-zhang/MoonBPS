///|
fn demo() -> Unit raise @bps.BpsError {
  let source = b"abcdefghijklmnopqrstuvwxyz00112233445566778899"
  let expected = b"abcdefg!?00112233445566778899abababababababababababababababababababababababababababa"
  let generated = @bps.create(
    source[:],
    expected[:],
    metadata=b"asset-map-v2"[:],
  )
  let patch = @bps.parse(generated)
  let output = @bps.apply(patch, source, block_bytes=7)
  guard output == expected else {
    abort("BPS1 output differs from the expected asset")
  }
  let counts = patch.counts()
  println(
    "verified bytes=\{output.length()} crc32=\{@bps.crc32(output[:]).to_string(radix=16)}",
  )
  println(
    "SourceRead=\{counts.source_read} TargetRead=\{counts.target_read} SourceCopy=\{counts.source_copy} TargetCopy=\{counts.target_copy}",
  )
}

///|
fn main {
  demo() catch {
    error => abort(error.message())
  }
}

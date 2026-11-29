///|
fn show_patch(patch : @bps.Patch, output : Bytes) -> Unit {
  let counts = patch.counts()
  let fingerprint = @bps.signature(output[:])
  println(
    "verified bytes=\{fingerprint.size} crc32=\{fingerprint.crc.to_string(radix=16)}",
  )
  println(
    "SourceRead=\{counts.source_read} TargetRead=\{counts.target_read} SourceCopy=\{counts.source_copy} TargetCopy=\{counts.target_copy}",
  )
}

///|
fn demo_route(
  first : @bps.Patch,
  second : @bps.Patch,
  present : @bps.ImageSignature,
  wanted : @bps.ImageSignature,
) -> Unit raise @bps.BpsError {
  let candidates = [
    @bps.Candidate::from_patch(
      "maps-v1-v2.bps",
      first.info(),
      first.byte_size().to_uint64(),
    ),
    @bps.Candidate::from_patch(
      "maps-v2-v3.bps",
      second.info(),
      second.byte_size().to_uint64(),
    ),
  ]
  let catalog = @bps.Catalog::new(candidates[:])
  guard catalog.route(present, wanted) is Some(route) else {
    abort("missing demo update route")
  }
  let steps = route.steps()
  guard steps.length() == 2 &&
    steps[0].id == "maps-v1-v2.bps" &&
    steps[1].id == "maps-v2-v3.bps" else {
    abort("catalog chose an unexpected route")
  }
  println("route steps=\{steps.length()} transfer=\{route.bytes()} bytes")
}

///|
fn demo() -> Unit raise @bps.BpsError {
  let source = b"abcdefghijklmnopqrstuvwxyz00112233445566778899"
  let v2 = b"abcdefg!?00112233445566778899abababababababababababababababababababababababababababa"
  let v3 = b"00112233445566778899abababababababababababababababababababababababababababababa[]"
  let one = @bps.parse(
    @bps.create(source[:], v2[:], metadata=b"asset-map-v2"[:]),
  )
  let v2_result = @bps.apply(one, source, block_bytes=7)
  guard v2_result == v2 else {
    abort("BPS1 output differs from the expected asset")
  }
  show_patch(one, v2_result)

  let two = @bps.parse(@bps.create(v2[:], v3[:], metadata=b"asset-map-v3"[:]))
  demo_route(one, two, @bps.signature(source[:]), @bps.signature(v3[:]))
  let combined = @bps.parse(@bps.compose(one, two))
  let preview = @bps.open_view(combined, @bps.Source::from_bytes(source))
  guard preview.read({ offset: 16UL, length: 12, }) == v3[16:28].to_owned() else {
    abort("the composed preview differs from the expected window")
  }
  preview.verify_target(window_bytes=13)
  guard @bps.apply(combined, source, block_bytes=17) == v3 else {
    abort("composed update produced incorrect bytes")
  }
  println(
    "composed bytes=\{combined.byte_size()}, preview and full CRC verified",
  )
}

///|
fn main {
  demo() catch {
    error => abort(error.message())
  }
}

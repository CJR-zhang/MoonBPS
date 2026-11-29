///|
#external
type Host

///|
extern "js" fn host_read_patch(
  host : Host,
  at : String,
  count : Int32,
) -> Bytes =
  #| (host, at, count) => host.readPatch(at, count)

///|
extern "js" fn host_read_source(
  host : Host,
  at : String,
  count : Int32,
) -> Bytes =
  #| (host, at, count) => host.readSource(at, count)

///|
extern "js" fn host_read_target(
  host : Host,
  at : String,
  count : Int32,
) -> Bytes =
  #| (host, at, count) => host.readTarget(at, count)

///|
extern "js" fn host_append(host : Host, bytes : Bytes) -> Unit =
  #| (host, bytes) => { host.append(bytes); }

///|
extern "js" fn fail_host(message : String) -> Unit =
  #| (message) => { throw new Error(message); }

///|
fn crc_text(value : UInt32) -> String {
  let hex = value.to_string(radix=16)
  "0x" + "00000000"[:8 - hex.length()].to_owned() + hex
}

///|
fn patch_summary(info : @bps.PatchInfo, counts : @bps.ActionCounts) -> String {
  let report : Json = {
    "sourceBytes": info.source_size.to_string(),
    "targetBytes": info.target_size.to_string(),
    "metadataBytes": info.metadata.length(),
    "sourceCRC32": crc_text(info.source_crc),
    "targetCRC32": crc_text(info.target_crc),
    "patchCRC32": crc_text(info.patch_crc),
    "actions": {
      "sourceRead": counts.source_read,
      "targetRead": counts.target_read,
      "sourceCopy": counts.source_copy,
      "targetCopy": counts.target_copy,
    },
  }
  report.stringify()
}

///|
fn range_source(
  host : Host,
  size : String,
  read : (Host, String, Int32) -> Bytes,
) -> @bps.Source {
  let size = @string.parse_uint64(size[:]) catch {
    _ => {
      fail_host("host input size is outside the UInt64 range")
      0UL
    }
  }
  { size, read: (at, count) => Ok(read(host, at.to_string(), count)), }
}

///|
pub fn inspect_patch(host : Host, patch_size : String) -> String {
  let source = range_source(host, patch_size, host_read_patch)
  try {
    let patch = @bps.open_patch(source)
    patch_summary(patch.info(), patch.counts())
  } catch {
    error => {
      fail_host(error.message())
      ""
    }
  }
}

///|
pub fn apply_patch(
  host : Host,
  patch_size : String,
  source_size : String,
  block_bytes : Int32,
) -> Unit {
  let patch_input = range_source(host, patch_size, host_read_patch)
  let source = range_source(host, source_size, host_read_source)
  let target : @bps.TargetStore = {
    read: (at, count) => Ok(host_read_target(host, at.to_string(), count)),
    append: bytes => {
      host_append(host, bytes.to_owned())
      Ok(())
    },
  }
  @bps.open_patch(patch_input, block_bytes~).apply_to(
    source,
    target,
    block_bytes~,
  ) catch {
    error => fail_host(error.message())
  }
}

///|
pub fn make_patch(source : Bytes, target : Bytes, metadata : Bytes) -> Bytes {
  @bps.create(source[:], target[:], metadata=metadata[:]) catch {
    error => {
      fail_host(error.message())
      b""
    }
  }
}

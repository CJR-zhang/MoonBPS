///|
#external
type Host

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
fn patch_summary(patch : @bps.Patch) -> String {
  let info = patch.info()
  let counts = patch.counts()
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
pub fn inspect_patch(data : Bytes) -> String {
  patch_summary(@bps.parse(data)) catch {
    error => {
      fail_host(error.message())
      ""
    }
  }
}

///|
fn apply_to_host(
  data : Bytes,
  host : Host,
  size : UInt64,
  block_bytes : Int32,
) -> Unit raise @bps.BpsError {
  let source : @bps.Source = {
    size,
    read: (at, count) => Ok(host_read_source(host, at.to_string(), count)),
  }
  let target : @bps.TargetStore = {
    read: (at, count) => Ok(host_read_target(host, at.to_string(), count)),
    append: bytes => {
      host_append(host, bytes.to_owned())
      Ok(())
    },
  }
  @bps.apply_to(@bps.parse(data), source, target, block_bytes~)
}

///|
pub fn apply_patch(
  data : Bytes,
  host : Host,
  source_size : String,
  block_bytes : Int32,
) -> Unit {
  let size = @string.parse_uint64(source_size[:]) catch {
    _ => {
      fail_host("host source size is outside the UInt64 range")
      return
    }
  }
  apply_to_host(data, host, size, block_bytes) catch {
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

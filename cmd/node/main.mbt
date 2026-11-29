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
extern "js" fn host_load_patch(host : Host, index : Int32) -> Bytes =
  #| (host, index) => host.loadPatch(index)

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
fn unsigned(value : String) -> UInt64 {
  @string.parse_uint64(value[:]) catch {
    _ => {
      fail_host("host input is outside the UInt64 range")
      0UL
    }
  }
}

///|
fn parse_crc(value : String) -> UInt32 {
  @string.parse_uint(value[:], base=16) catch {
    _ => {
      fail_host("host CRC-32 is outside the eight-digit hexadecimal range")
      0U
    }
  }
}

///|
fn range_source(
  host : Host,
  size : String,
  read : (Host, String, Int32) -> Bytes,
) -> @bps.Source {
  {
    size: unsigned(size),
    read: (at, count) => Ok(read(host, at.to_string(), count)),
  }
}

///|
fn host_writer(host : Host) -> (BytesView) -> Result[Unit, String] {
  bytes => {
    host_append(host, bytes.to_owned())
    Ok(())
  }
}

///|
fn patch_summary(patch : @bps.PatchStream) -> String {
  let info = patch.info()
  let counts = patch.counts()
  let report : Json = {
    "patchBytes": patch.byte_size(),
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
pub fn inspect_patch(host : Host, patch_size : String) -> String {
  let source = range_source(host, patch_size, host_read_patch)
  patch_summary(@bps.open_patch(source)) catch {
    error => {
      fail_host(error.message())
      ""
    }
  }
}

///|
pub fn extract_metadata(host : Host, patch_size : String) -> Bytes {
  let source = range_source(host, patch_size, host_read_patch)
  @bps.open_patch(source).info().metadata.to_owned() catch {
    error => {
      fail_host(error.message())
      b""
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
    append: host_writer(host),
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
pub fn write_created_patch(
  source : Bytes,
  target : Bytes,
  metadata : Bytes,
  host : Host,
) -> Unit {
  ignore(
    @bps.create_to(
      source[:],
      target[:],
      host_writer(host),
      metadata=metadata[:],
    ),
  ) catch {
    error => fail_host(error.message())
  }
}

///|
pub fn write_linear_patch(
  host : Host,
  source_size : String,
  target_size : String,
  metadata : Bytes,
) -> Unit {
  let source = range_source(host, source_size, host_read_source)
  let target = range_source(host, target_size, host_read_target)
  ignore(
    @bps.create_linear_to(
      source,
      target,
      host_writer(host),
      metadata=metadata[:],
    ),
  ) catch {
    error => fail_host(error.message())
  }
}

///|
pub fn compose_patches(first : Bytes, second : Bytes, host : Host) -> Unit {
  ignore(
    @bps.compose_to(@bps.parse(first), @bps.parse(second), host_writer(host)),
  ) catch {
    error => fail_host(error.message())
  }
}

///|
pub fn compose_patch_chain(host : Host, patch_count : Int32) -> Unit {
  ignore(
    @bps.compose_chain_to(
      patch_count,
      index => @bps.parse(host_load_patch(host, index)),
      host_writer(host),
    ),
  ) catch {
    error => fail_host(error.message())
  }
}

///|
pub fn source_checksum(host : Host, source_size : String) -> String {
  let source = range_source(host, source_size, host_read_source)
  crc_text(source.checksum()) catch {
    error => {
      fail_host(error.message())
      ""
    }
  }
}

///|
pub fn preview_patch(
  data : Bytes,
  host : Host,
  source_size : String,
  offset : String,
  length : Int32,
) -> Bytes {
  let source = range_source(host, source_size, host_read_source)
  try {
    let view = @bps.open_view(@bps.parse(data), source)
    view.read({ offset: unsigned(offset), length, })
  } catch {
    error => {
      fail_host(error.message())
      b""
    }
  }
}

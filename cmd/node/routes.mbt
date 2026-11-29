///|
#external
type CandidateList

///|
extern "js" fn list_length(items : CandidateList) -> Int32 =
  #| items => items.length

///|
extern "js" fn value(
  items : CandidateList,
  index : Int32,
  field : String,
) -> String =
  #| (items, index, field) => items[index][field]

///|
fn candidate_at(list : CandidateList, index : Int32) -> @bps.Candidate {
  {
    id: value(list, index, "id"),
    source: {
      size: unsigned(value(list, index, "sourceBytes")),
      crc: parse_crc(value(list, index, "sourceCRC32")),
    },
    target: {
      size: unsigned(value(list, index, "targetBytes")),
      crc: parse_crc(value(list, index, "targetCRC32")),
    },
    patch_bytes: unsigned(value(list, index, "patchBytes")),
  }
}

///|
fn route_step(step : @bps.Candidate) -> Json {
  {
    "id": step.id,
    "patchBytes": step.patch_bytes.to_string(),
    "sourceBytes": step.source.size.to_string(),
    "sourceCRC32": crc_text(step.source.crc),
    "targetBytes": step.target.size.to_string(),
    "targetCRC32": crc_text(step.target.crc),
  }
}

///|
pub fn choose_route(
  source_size : String,
  source_crc : String,
  target_size : String,
  target_crc : String,
  items : CandidateList,
) -> String {
  let length = list_length(items)
  guard length >= 0 && length <= @bps.max_catalog_patches else {
    fail_host("patch catalog budget exceeded")
    return ""
  }
  let candidates = Array::makei(length, i => candidate_at(items, i))
  let source : @bps.ImageSignature = {
    size: unsigned(source_size),
    crc: parse_crc(source_crc),
  }
  let target : @bps.ImageSignature = {
    size: unsigned(target_size),
    crc: parse_crc(target_crc),
  }
  try {
    let catalog = @bps.Catalog::new(candidates[:])
    match catalog.route(source, target) {
      None => "null"
      Some(route) => {
        let result : Json = {
          "totalBytes": route.bytes().to_string(),
          "steps": Json::array(route.steps().to_owned().map(route_step)),
        }
        result.stringify()
      }
    }
  } catch {
    error => {
      fail_host(error.message())
      ""
    }
  }
}

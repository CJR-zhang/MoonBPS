///|
fn version_sig(version : Int32) -> ImageSignature {
  { size: 100UL, crc: version.reinterpret_as_uint(), }
}

///|
fn candidate(id : String, from : Int32, to : Int32, size : UInt64) -> Candidate {
  { id, source: version_sig(from), target: version_sig(to), patch_bytes: size, }
}

///|
fn route_ids(route : Route) -> Array[String] {
  route.steps().to_owned().map(step => step.id)
}

///|
test "catalog minimizes downloaded bytes and preserves alternatives under a hop limit" {
  let patches = [
    candidate("a-to-b", 1, 2, 25UL),
    candidate("b-to-c", 2, 3, 25UL),
    candidate("c-to-d", 3, 4, 25UL),
    candidate("a-to-c", 1, 3, 60UL),
    candidate("a-to-d", 1, 4, 250UL),
    candidate("c-to-a", 3, 1, 19UL),
  ]
  let catalog = Catalog::new(patches[:])
  let route = catalog.route(version_sig(1), version_sig(4)).unwrap()
  assert_eq(route_ids(route), ["a-to-b", "b-to-c", "c-to-d"])
  assert_eq(route.bytes(), 75UL)
  let options = { ..RouteOptions::default(), max_hops: 2, }
  let route = catalog.route(version_sig(1), version_sig(4), options~).unwrap()
  assert_eq(route_ids(route), ["a-to-c", "c-to-d"])
  assert_eq(route.bytes(), 85UL)
  let options = { ..options, max_patch_bytes: 80UL, }
  assert_true(catalog.route(version_sig(1), version_sig(4), options~) is None)
}

///|
test "catalog tie breaks consistently across the input order" {
  let patches = [
    candidate("b-direct", 0, 3, 50UL),
    candidate("a-direct", 0, 3, 50UL),
    candidate("a-first", 0, 1, 20UL),
    candidate("a-second", 1, 3, 30UL),
  ]
  for order in [patches, patches.rev()] {
    let route = Catalog::new(order[:])
      .route(version_sig(0), version_sig(3))
      .unwrap()
    assert_eq(route_ids(route), ["a-direct"])
  }
}

///|
test "catalog has exact identity, handles missing paths and stops at the label budget" {
  let patches = [candidate("a", 0, 1, 19UL), candidate("b", 1, 2, 19UL)]
  let catalog = Catalog::new(patches[:])
  let zero = catalog.route(version_sig(5), version_sig(5)).unwrap()
  assert_eq(zero.bytes(), 0UL)
  assert_eq(zero.steps().length(), 0)
  assert_true(catalog.route(version_sig(2), version_sig(0)) is None)
  assert_true(catalog.route({ size: 99UL, crc: 0U, }, version_sig(2)) is None)
  let options = { ..RouteOptions::default(), max_labels: 1, }
  let limited : Result[Route?, BpsError] = Ok(
    catalog.route(version_sig(0), version_sig(2), options~),
  ) catch {
    e => Err(e)
  }
  assert_true(limited is Err(Limit(_)))
}

///|
test "catalog rejects duplicate IDs and dodges cost overflow" {
  let duplicate = [candidate("same", 0, 1, 19UL), candidate("same", 0, 2, 20UL)]
  let bad : Result[Catalog, BpsError] = Ok(Catalog::new(duplicate[:])) catch {
    e => Err(e)
  }
  assert_true(bad is Err(Incompatible(_)))
  let catalog = Catalog::new([
    candidate("huge", 0, 1, max_u64),
    candidate("rest", 1, 2, 19UL),
  ])
  let options = { ..RouteOptions::default(), max_patch_bytes: max_u64, }
  assert_eq(
    catalog.route(version_sig(0), version_sig(1), options~).unwrap().bytes(),
    max_u64,
  )
  assert_true(catalog.route(version_sig(0), version_sig(2), options~) is None)
}

///|
fn walk_all(
  edges : Array[Candidate],
  from : ImageSignature,
  to : ImageSignature,
  remaining : Int32,
) -> UInt64? {
  if from == to {
    return Some(0UL)
  }
  if remaining == 0 {
    return None
  }
  let mut cost = None
  for edge in edges {
    if edge.source != from {
      continue
    }
    if walk_all(edges, edge.target, to, remaining - 1) is Some(rest) {
      let total = edge.patch_bytes + rest
      if !(cost is Some(previous) && previous <= total) {
        cost = Some(total)
      }
    }
  }
  cost
}

///|
test "catalog search matches exhaustive bounded walks on generated directed graphs" {
  for seed in 0..<7 {
    let edges = []
    for from in 0..<5 {
      for to in 0..<5 {
        let val = from * 73 + to * 53 + seed * 19
        if val % 4 > 0 && from != to {
          edges.push(
            candidate("\{from}/\{to}", from, to, (19 + val % 121).to_uint64()),
          )
        }
      }
    }
    let catalog = Catalog::new(edges[:])
    for hops in 0..<5 {
      let options = { ..RouteOptions::default(), max_hops: hops, }
      let from = version_sig(0)
      for to in 0..<5 {
        let to = version_sig(to)
        let route = catalog.route(from, to, options~)
        assert_eq(
          route.map(value => value.bytes()),
          walk_all(edges, from, to, hops),
        )
      }
    }
  }
}

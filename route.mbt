///|
pub(all) struct Candidate {
  id : String
  source : ImageSignature
  target : ImageSignature
  patch_bytes : UInt64
}

///|
pub fn Candidate::from_patch(
  id : String,
  info : PatchInfo,
  patch_bytes : UInt64,
) -> Candidate {
  {
    id,
    source: info.source_signature(),
    target: info.target_signature(),
    patch_bytes,
  }
}

///|
pub(all) struct RouteOptions {
  max_hops : Int32
  max_labels : Int32
  max_patch_bytes : UInt64
}

///|
pub fn RouteOptions::default() -> RouteOptions {
  { max_hops: 8, max_labels: 100000, max_patch_bytes: 512UL * 1024UL * 1024UL, }
}

///|
pub struct Route {
  priv edges : Array[Candidate]
  priv total_bytes : UInt64
}

///|
pub fn Route::steps(self : Route) -> ArrayView[Candidate] {
  self.edges[:]
}

///|
pub fn Route::bytes(self : Route) -> UInt64 {
  self.total_bytes
}

///|
priv struct CatalogEdge {
  patch : Candidate
  destination : Int32
}

///|
pub struct Catalog {
  priv vertices : Map[ImageSignature, Int32]
  priv edges : Array[Array[CatalogEdge]]
}

///|
fn Catalog::vertex(self : Catalog, signature : ImageSignature) -> Int32 {
  match self.vertices.get(signature) {
    Some(index) => index
    None => {
      let index = self.edges.length()
      self.vertices[signature] = index
      self.edges.push([])
      index
    }
  }
}

///|
pub let max_catalog_patches : Int32 = 16384

///|
/// Build a reusable directed graph. IDs must uniquely name the patch files.
pub fn Catalog::new(
  candidates : ArrayView[Candidate],
) -> Catalog raise BpsError {
  guard candidates.length() <= max_catalog_patches else {
    raise Limit("patch catalog budget exceeded")
  }
  let sorted = candidates.to_owned()
  sorted.sort_by_key(candidate => candidate.id)
  let catalog = { vertices: {}, edges: [], }
  let mut previous = ""
  for candidate in sorted {
    guard candidate.id != "" && candidate.id != previous else {
      raise Incompatible("patch catalog IDs must be non-empty and unique")
    }
    guard candidate.patch_bytes >= 19UL else {
      raise Incompatible(
        "patch catalog wire size must include the BPS1 header and footer",
      )
    }
    let from = catalog.vertex(candidate.source)
    let destination = catalog.vertex(candidate.target)
    catalog.edges[from].push({ patch: candidate, destination, })
    previous = candidate.id
  }
  catalog
}

///|
priv struct Label {
  vertex : Int32
  hops : Int32
  cost : UInt64
  parent : (Int32, Candidate)?
}

///|
priv struct Search {
  options : RouteOptions
  labels : Array[Label]
  best : Map[(Int32, Int32), Int32]
  pending : @priority_queue.PriorityQueue[@cmp.Reverse[(UInt64, Int32, Int32)]]
}

///|
fn Search::new(start : Int32, options : RouteOptions) -> Search {
  {
    options,
    labels: [{ vertex: start, hops: 0, cost: 0UL, parent: None, }],
    best: Map::from_array([((start, 0), 0)]),
    pending: @priority_queue.PriorityQueue::PriorityQueue([
      @cmp.Reverse((0UL, 0, 0)),
    ]),
  }
}

///|
fn Search::enter(
  self : Search,
  edge : CatalogEdge,
  from : Label,
  parent : Int32,
) -> Unit raise BpsError {
  let width = edge.patch.patch_bytes
  if width > self.options.max_patch_bytes - from.cost {
    return
  }
  let hops = from.hops + 1
  let cost = from.cost + width
  let key = (edge.destination, hops)
  if self.best.get(key) is Some(prior) && self.labels[prior].cost <= cost {
    return
  }
  guard self.labels.length() < self.options.max_labels else {
    raise Limit("route label budget exceeded")
  }
  let id = self.labels.length()
  self.labels.push({
    vertex: edge.destination,
    hops,
    cost,
    parent: Some((parent, edge.patch)),
  })
  self.best[key] = id
  self.pending.push(@cmp.Reverse((cost, hops, id)))
}

///|
fn Search::route(self : Search, last : Int32) -> Route {
  let edges = []
  let mut cursor = last
  while self.labels[cursor].parent is Some((parent, edge)) {
    edges.push(edge)
    cursor = parent
  }
  edges.rev_in_place()
  { edges, total_bytes: self.labels[last].cost, }
}

///|
/// Find the lowest total patch-byte cost subject to hop and byte budgets.
/// Equal costs prefer fewer hops, then stable traversal by candidate ID.
pub fn Catalog::route(
  self : Catalog,
  source : ImageSignature,
  target : ImageSignature,
  options~ : RouteOptions = RouteOptions::default(),
) -> Route? raise BpsError {
  guard options.max_hops >= 0 &&
    options.max_hops <= max_catalog_patches &&
    options.max_labels >= 1 else {
    raise Limit("invalid route search budget")
  }
  if source == target {
    return Some({ edges: [], total_bytes: 0UL, })
  }
  guard options.max_hops > 0 else { return None }
  guard self.vertices.get(source) is Some(start) &&
    self.vertices.get(target) is Some(finish) else {
    return None
  }
  let search = Search::new(start, options)
  while search.pending.pop() is Some(@cmp.Reverse((_, _, id))) {
    let label = search.labels[id]
    if search.best.get((label.vertex, label.hops)) != Some(id) {
      continue
    }
    if label.vertex == finish {
      return Some(search.route(id))
    }
    if label.hops < options.max_hops {
      for edge in self.edges[label.vertex] {
        search.enter(edge, label, id)
      }
    }
  }
  None
}

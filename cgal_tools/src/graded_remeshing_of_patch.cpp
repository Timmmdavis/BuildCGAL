// Graded isotropic remeshing of a PATCH of a crack surface (BuildCGAL, written for CutAndDisplaceJuliaFluidFrac P8).
// Usage: graded_remeshing_of_patch <mesh.off> <h> <hf> <TriNos.txt> [growth=1.3] [iterations=8] [fixed.txt] [band=0] [smooth=10]
//                                  [reference.txt]
//   TriNos.txt  triangle numbers (1-based, whitespace separated) of the patch to remesh; every other triangle is
//               returned unchanged (same vertices, same coordinates).
//   h, hf, growth, iterations, band, smooth: as graded_remeshing (target length hf at the mesh border, the crack
//               front, growing by `growth` per row up to h). h == hf gives a uniform target length (the plain
//               isotropic_remeshing_of_patch_example, but with its border protected).
//   fixed.txt   optional vertex numbers (0-based, one per line) that must not be moved or removed ("-" = none).
//   reference.txt  optional segments "x1 y1 z1 x2 y2 z2" (one per line; a point: both ends equal) to grade the target
//               length from INSTEAD of the mesh border ("-" = none, the default): hf at the reference geometry, growing
//               by `growth` per row away from it up to h. E.g. a crack's edges projected on a surface mesh above it,
//               so the surface is fine over the crack's footprint (CutAndDisplaceJuliaFluidFrac, bowl cracks).
// Differences from isotropic_remeshing_of_patch_example (which relaxes and collapses the patch border):
//   - the patch border (edges between a patch triangle and a triangle outside it) and the mesh border (the front)
//     are constrained AND protected: never split, collapsed or moved; their vertices are held fixed, so the
//     remeshed patch stitches exactly to the unchanged rest of the mesh and the front is kept exactly;
//   - the target length is graded from the front as in graded_remeshing (distance to the ORIGINAL front);
//   - angle smoothing afterwards is applied to the patch triangles only.
// Writes the whole mesh (patch remeshed) as OFF to stdout.
#include <CGAL/Exact_predicates_inexact_constructions_kernel.h>
#include <CGAL/Surface_mesh.h>
#include <CGAL/Polygon_mesh_processing/remesh.h>
#include <CGAL/Polygon_mesh_processing/angle_and_area_smoothing.h>
#include <CGAL/AABB_tree.h>
#include <CGAL/AABB_traits_3.h>
#include <CGAL/AABB_segment_primitive_3.h>

#include <algorithm>
#include <cmath>
#include <cstdlib>
#include <fstream>
#include <iostream>
#include <memory>
#include <optional>
#include <string>
#include <vector>

typedef CGAL::Exact_predicates_inexact_constructions_kernel K;
typedef K::FT FT;
typedef K::Point_3 Point_3;
typedef K::Segment_3 Segment_3;
typedef CGAL::Surface_mesh<Point_3> Mesh;
typedef boost::graph_traits<Mesh>::vertex_descriptor vertex_descriptor;
typedef boost::graph_traits<Mesh>::halfedge_descriptor halfedge_descriptor;
typedef std::vector<Segment_3>::const_iterator SegIt;
typedef CGAL::AABB_segment_primitive_3<K, SegIt> Primitive;
typedef CGAL::AABB_traits_3<K, Primitive> Traits;
typedef CGAL::AABB_tree<Traits> Tree;
namespace PMP = CGAL::Polygon_mesh_processing;

// The sizing field, following the PMPSizingField concept (same layout as CGAL's
// Uniform_sizing_field, but the size depends on the distance to the front).
class Front_graded_sizing_field
  : public PMP::internal::Sizing_field_base<Mesh,
             boost::property_map<Mesh, CGAL::vertex_point_t>::const_type>
{
public:
  typedef FT FT_;
  Front_graded_sizing_field(std::shared_ptr<Tree> tree, FT h, FT hf, FT growth, FT band, const Mesh& m)
    : m_tree(tree), m_h(h), m_hf(hf), m_c(2.0 * (growth - 1.0) / std::sqrt(3.0)), m_band(band),
      m_vpm(get(CGAL::vertex_point, m)) {}

  // Target length at a point
  FT size_at(const Point_3& p) const
  {
    const FT d = std::sqrt(CGAL::to_double(m_tree->squared_distance(p)));
    return (std::min)(m_h, m_hf + m_c * (std::max)(FT(0), d - m_band));
  }

  FT at(const vertex_descriptor v, const Mesh&) const { return size_at(get(m_vpm, v)); }

  // An edge is judged by the target length at its midpoint
  FT target_length(const vertex_descriptor a, const vertex_descriptor b) const
  {
    return size_at(CGAL::midpoint(get(m_vpm, a), get(m_vpm, b)));
  }

  std::optional<FT> is_too_long(const vertex_descriptor a, const vertex_descriptor b, const Mesh&) const
  {
    const FT sqlen = CGAL::squared_distance(get(m_vpm, a), get(m_vpm, b));
    const FT sqt = CGAL::square(4. / 3. * target_length(a, b));
    if (sqlen > sqt) return sqlen / sqt;
    return std::nullopt;
  }

  std::optional<FT> is_too_short(const halfedge_descriptor h, const Mesh& m) const
  {
    const vertex_descriptor a = source(h, m), b = target(h, m);
    const FT sqlen = CGAL::squared_distance(get(m_vpm, a), get(m_vpm, b));
    const FT sqt = CGAL::square(4. / 5. * target_length(a, b));
    if (sqlen < sqt) return sqlen / sqt;
    return std::nullopt;
  }

  Point_3 split_placement(const halfedge_descriptor h, const Mesh& m) const
  {
    return CGAL::midpoint(get(m_vpm, target(h, m)), get(m_vpm, source(h, m)));
  }

  void register_split_vertex(const vertex_descriptor, const Mesh&) {}

private:
  std::shared_ptr<Tree> m_tree;
  FT m_h, m_hf, m_c, m_band;
  boost::property_map<Mesh, CGAL::vertex_point_t>::const_type m_vpm;
};

int main(int argc, char* argv[])
{
  if (argc < 5) {
    std::cerr << "Usage: " << argv[0]
              << " <mesh.off> <h> <hf> <TriNos.txt> [growth=1.3] [iterations=8] [fixed.txt] [band=0] [smooth=10] [reference.txt]" << std::endl;
    return 2;
  }
  std::ifstream input(argv[1]);
  Mesh mesh;
  if (!input || !(input >> mesh) || !CGAL::is_triangle_mesh(mesh)) {
    std::cerr << "Not a valid input file: " << argv[1] << std::endl;
    return 1;
  }
  const FT h = std::atof(argv[2]);
  const FT hf = std::atof(argv[3]);
  const std::string tri_file = argv[4];
  const FT growth = argc > 5 ? std::atof(argv[5]) : 1.3;
  const unsigned int nb_iter = argc > 6 ? std::atoi(argv[6]) : 8;
  const std::string fixed_file = argc > 7 ? argv[7] : "";
  const FT band = argc > 8 ? std::atof(argv[8]) : 0.0;
  const unsigned int smooth_iter = argc > 9 ? std::atoi(argv[9]) : 10;
  const std::string reference_file = argc > 10 ? argv[10] : "-";
  if (!(h > 0) || !(hf > 0) || hf > h || !(growth >= 1)) {
    std::cerr << "Need h > 0, 0 < hf <= h and growth >= 1" << std::endl;
    return 2;
  }
  // the patch
  typedef boost::graph_traits<Mesh>::face_descriptor face_descriptor;
  typedef boost::graph_traits<Mesh>::edge_descriptor edge_descriptor;
  auto selected = mesh.add_property_map<face_descriptor, int>("f:selected", 0).first;
  std::vector<face_descriptor> patch;
  {
    std::ifstream tf(tri_file);
    if (!tf) { std::cerr << "ERROR: could not open triangle number file: " << tri_file << std::endl; return 1; }
    const std::size_t nf = num_faces(mesh);
    long id;
    while (tf >> id) {
      if (id < 1 || static_cast<std::size_t>(id) > nf) {
        std::cerr << "ERROR: triangle number " << id << " out of range 1.." << nf << std::endl;
        return 1;
      }
      face_descriptor f(static_cast<Mesh::size_type>(id - 1));
      if (get(selected, f) == 0) { put(selected, f, 1); patch.push_back(f); }
    }
  }
  if (patch.empty()) { std::cout.precision(13); std::cout.setf(std::ios::fixed, std::ios::floatfield); std::cout << mesh << std::endl; return 0; }
  // the reference for the sizing field: the front (all border edges), or the segments in reference.txt
  std::vector<Segment_3> front;
  if (reference_file != "-" && !reference_file.empty()) {
    std::ifstream rf(reference_file);
    if (!rf) { std::cerr << "ERROR: could not open reference segment file: " << reference_file << std::endl; return 1; }
    double x1, y1, z1, x2, y2, z2;
    while (rf >> x1 >> y1 >> z1 >> x2 >> y2 >> z2) {
      Point_3 a(x1, y1, z1), b(x2, y2, z2);
      front.emplace_back(a, a == b ? Point_3(x2 + 1e-12, y2, z2) : b);   // a point: a tiny segment
    }
    if (front.empty()) { std::cerr << "ERROR: no segments in " << reference_file << std::endl; return 1; }
  } else {
    for (halfedge_descriptor hd : halfedges(mesh))
      if (is_border(hd, mesh))
        front.emplace_back(mesh.point(source(hd, mesh)), mesh.point(target(hd, mesh)));
    if (front.empty()) { std::cerr << "Mesh has no border (closed surface): nothing to grade towards" << std::endl; return 1; }
  }
  auto tree = std::make_shared<Tree>(front.begin(), front.end());
  tree->accelerate_distance_queries();
  Front_graded_sizing_field sizing(tree, h, hf, growth > 1 ? growth : FT(1.0000001), band, mesh);
  // Protected edges must not be longer than 4/3 of the target length there (CGAL precondition; longer ones would
  // give poor triangles or no termination). The front is the caller's job (resample it at hf, as GradedRemesh does);
  // where the patch border is too long for the target, the patch is grown by the outside triangle across that edge
  // (towards the interior, where the target length is larger) until every patch-border edge is short enough.
  auto too_long = [&](halfedge_descriptor hd) {
    const Point_3& a = mesh.point(source(hd, mesh));
    const Point_3& b = mesh.point(target(hd, mesh));
    return CGAL::squared_distance(a, b) > CGAL::square(4. / 3. * sizing.size_at(CGAL::midpoint(a, b)));
  };
  for (halfedge_descriptor hd : halfedges(mesh))
    if (is_border(hd, mesh) && too_long(hd)) {
      std::cerr << "ERROR: front edges longer than 4/3 of the target length hf: resample the front first" << std::endl;
      return 1;
    }
  std::size_t grown = 0;
  for (bool changed = true; changed;) {
    changed = false;
    for (face_descriptor f : std::vector<face_descriptor>(patch)) {
      for (halfedge_descriptor hd : halfedges_around_face(halfedge(f, mesh), mesh)) {
        halfedge_descriptor op = opposite(hd, mesh);
        if (is_border(op, mesh)) continue;
        face_descriptor g = face(op, mesh);
        if (get(selected, g) == 1 || !too_long(hd)) continue;
        put(selected, g, 1); patch.push_back(g); ++grown; changed = true;
      }
    }
  }
  if (grown > 0) std::cerr << "patch grown by " << grown << " triangles (patch border longer than 4/3 of the target)" << std::endl;
  // constrained + protected edges: the front and the patch border; their vertices are fixed
  auto ecm = mesh.add_property_map<edge_descriptor, bool>("e:constrained", false).first;
  auto vcm = mesh.add_property_map<vertex_descriptor, bool>("v:fixed", false).first;
  for (edge_descriptor e : edges(mesh)) {
    halfedge_descriptor a = halfedge(e, mesh), b = opposite(a, mesh);
    const bool in_a = !is_border(a, mesh) && get(selected, face(a, mesh)) == 1;
    const bool in_b = !is_border(b, mesh) && get(selected, face(b, mesh)) == 1;
    if (is_border(e, mesh) || in_a != in_b) {
      put(ecm, e, true);
      put(vcm, source(a, mesh), true);
      put(vcm, target(a, mesh), true);
    }
  }
  if (!fixed_file.empty() && fixed_file != "-") {
    std::ifstream ff(fixed_file);
    std::size_t i;
    while (ff >> i)
      if (i < num_vertices(mesh)) put(vcm, vertex_descriptor(static_cast<Mesh::size_type>(i)), true);
  }
  PMP::isotropic_remeshing(
      patch, sizing, mesh,
      CGAL::parameters::number_of_iterations(nb_iter)
          .face_patch_map(selected)
          .edge_is_constrained_map(ecm)
          .vertex_is_constrained_map(vcm)
          .protect_constraints(true)
          .number_of_relaxation_steps(15));
  // angle smoothing of the patch triangles only (constrained vertices held)
  if (smooth_iter > 0) {
    std::vector<face_descriptor> remeshed;
    for (face_descriptor f : faces(mesh))
      if (get(selected, f) == 1) remeshed.push_back(f);
    for (vertex_descriptor v : vertices(mesh))
      if (is_border(v, mesh)) put(vcm, v, true);
    PMP::angle_and_area_smoothing(remeshed, mesh,
        CGAL::parameters::number_of_iterations(smooth_iter)
            .vertex_is_constrained_map(vcm)
            .use_area_smoothing(false)
            .use_safety_constraints(true));
  }
  mesh.remove_property_map(ecm);
  mesh.remove_property_map(vcm);
  mesh.remove_property_map(selected);
  mesh.collect_garbage();
  std::cout.setf(std::ios::fixed, std::ios::floatfield);
  std::cout.precision(13);
  std::cout << mesh << std::endl;
  return 0;
}

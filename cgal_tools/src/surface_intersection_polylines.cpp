// Intersection curves of two triangulated surfaces (BuildCGAL, written for CutAndDisplaceJuliaFluidFrac: the TRACE
// where a crack surface cuts a topography mesh).
// Usage: surface_intersection_polylines <mesh1.off> <mesh2.off>
//   Both meshes: triangle meshes, open or closed, each free of self-intersections (checked: error if not).
// Output (stdout, text):
//   line 1: the number of polylines P
//   then for each polyline: a line "n closed" (n points; closed = 1 if the curve is a loop, its first point repeated
//   at the end, else 0), followed by n lines "x y z" (17 significant digits).
// The polylines are CGAL::Polygon_mesh_processing::intersection_polylines' (CGAL >= 6.2; surface_intersection before):
// exact predicates (EPICK), the points are
// where the edges of each mesh cross the faces of the other, chained in order along each curve.
#include <CGAL/Exact_predicates_inexact_constructions_kernel.h>
#include <CGAL/Surface_mesh.h>
#include <CGAL/Polygon_mesh_processing/intersection_polylines.h>
#include <CGAL/Polygon_mesh_processing/self_intersections.h>

#include <exception>
#include <fstream>
#include <iostream>
#include <iterator>
#include <vector>

typedef CGAL::Exact_predicates_inexact_constructions_kernel K;
typedef K::Point_3 Point_3;
typedef CGAL::Surface_mesh<Point_3> Mesh;
namespace PMP = CGAL::Polygon_mesh_processing;

static bool read_mesh(const char* path, Mesh& mesh)
{
  std::ifstream input(path);
  if (!input || !(input >> mesh) || !CGAL::is_triangle_mesh(mesh)) {
    std::cerr << "Not a valid input file (triangle mesh in OFF format): " << path << std::endl;
    return false;
  }
  if (PMP::does_self_intersect(mesh)) {
    std::cerr << "ERROR: the mesh in " << path << " intersects itself" << std::endl;
    return false;
  }
  return true;
}

int main(int argc, char* argv[])
{
  if (argc < 3) {
    std::cerr << "Usage: " << argv[0] << " <mesh1.off> <mesh2.off>" << std::endl;
    return 2;
  }
  Mesh mesh1, mesh2;
  if (!read_mesh(argv[1], mesh1) || !read_mesh(argv[2], mesh2)) return 1;

  std::vector<std::vector<Point_3> > polylines;
  try {
    PMP::intersection_polylines(mesh1, mesh2, std::back_inserter(polylines));
  } catch (const std::exception& e) {
    std::cerr << "ERROR: intersection_polylines failed: " << e.what() << std::endl;
    return 1;
  }

  std::cout.precision(17);
  std::cout << polylines.size() << "\n";
  for (const std::vector<Point_3>& line : polylines) {
    const bool closed = line.size() > 2 && line.front() == line.back();
    std::cout << line.size() << " " << (closed ? 1 : 0) << "\n";
    for (const Point_3& p : line) std::cout << p.x() << " " << p.y() << " " << p.z() << "\n";
  }
  std::cerr << "- " << polylines.size() << " intersection polyline(s)" << std::endl;
  return 0;
}

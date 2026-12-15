"""
    BuildCGAL

Julia wrappers around six small CGAL command-line tools used for meshing:
advancing-front surface reconstruction, isotropic remeshing (whole mesh or a
patch), isotropic remeshing graded towards the mesh border (the crack front;
whole mesh or a patch with its border protected) and connected components.

The tools come prebuilt. `] add BuildCGAL` downloads the right binaries for
your machine as a Julia artifact, so there is nothing to compile and no PATH
or other system settings to change. Each wrapper writes its result to a file in
the current directory and returns that file's path.

To use binaries you built yourself (see `cgal_tools/` in the repository), set
the environment variable `BUILDCGAL_TOOLS_DIR` to the folder that contains them.
`BuildCGAL.tools_dir()` shows which folder is in use.
"""
module BuildCGAL

using Artifacts

const ARTIFACTS_TOML = joinpath(@__DIR__, "..", "Artifacts.toml")
const TOOLS_ENV = "BUILDCGAL_TOOLS_DIR"

"""
    tools_dir() -> String

Folder holding the CGAL tool executables: `ENV["BUILDCGAL_TOOLS_DIR"]` if set,
otherwise the prebuilt artifact for this platform.
"""
function tools_dir()
    override = get(ENV, TOOLS_ENV, "")
    if !isempty(override)
        isdir(override) || error("$TOOLS_ENV is set to \"$override\", which is not a folder.")
        return override
    end
    hash = artifact_hash("cgal_tools", ARTIFACTS_TOML)
    if hash === nothing
        platform = Base.BinaryPlatforms.triplet(Base.BinaryPlatforms.HostPlatform())
        error("""
            BuildCGAL has no prebuilt CGAL tools for this platform ($platform).
            Build them from the `cgal_tools` folder of the BuildCGAL repository and set
            ENV["$TOOLS_ENV"] to the folder containing the executables.""")
    end
    if !artifact_exists(hash)
        error("""
            The prebuilt CGAL tools have not been downloaded yet.
            Run `import Pkg; Pkg.instantiate()` (or re-run `] add BuildCGAL`) to fetch them.""")
    end
    return joinpath(artifact_path(hash), "bin")
end

"""
    tool(name) -> String

Full path of the CGAL tool `name` (without `.exe`), checking that it exists.
"""
function tool(name::AbstractString)
    exe = joinpath(tools_dir(), Sys.iswindows() ? "$name.exe" : name)
    isfile(exe) || error("CGAL tool not found: $exe")
    return exe
end

# Run a tool, sending its stdout to `outfile`. The tool's own messages (stderr)
# go straight to the REPL. Throws if the tool fails.
function run_tool(name, args, outfile)
    exe = tool(name)
    cmd = `$exe $args`
    @debug "Running CGAL tool" cmd outfile
    proc = run(pipeline(ignorestatus(cmd); stdout = outfile, stderr = stderr))
    success(proc) ||
        error("CGAL tool `$name` failed (exit code $(proc.exitcode)). Command: $cmd")
    return outfile
end

"""
    SurfaceIntersectionCGAL(Mesh1Dir, Mesh2Dir) -> String

Intersection curves of the two triangle meshes in the `.off` files `Mesh1Dir` and `Mesh2Dir` (open or closed, each
free of self-intersections), e.g. the TRACE where a crack surface cuts a topography mesh
(`CGAL::Polygon_mesh_processing::intersection_polylines`, exact predicates). Writes `SurfaceIntersection.txt` in the
current directory and returns its path; read it with `ReadPolylines`. Needs the `surface_intersection_polylines` tool
(CGAL tools release `cgal-tools-v5` on).
"""
function SurfaceIntersectionCGAL(Mesh1Dir, Mesh2Dir)
    out = joinpath(pwd(), "SurfaceIntersection.txt")
    run_tool("surface_intersection_polylines", [Mesh1Dir, Mesh2Dir], out)
end

"""
    ReadPolylines(path) -> Vector{NamedTuple}

Read the output of `SurfaceIntersectionCGAL`: one `(points, closed)` per intersection curve, `points` an n x 3 matrix
in order along the curve (a closed curve repeats its first point at the end).
"""
function ReadPolylines(path)
    lines = filter(!isempty, strip.(readlines(path)))
    P = parse(Int, lines[1]); k = 2
    out = NamedTuple{(:points, :closed),Tuple{Matrix{Float64},Bool}}[]
    for _ in 1:P
        n, closed = parse.(Int, split(lines[k])); k += 1
        points = reduce(vcat, [parse.(Float64, split(lines[k + i - 1]))' for i in 1:n])
        push!(out, (points = points, closed = closed == 1)); k += n
    end
    return out
end

"""
    AdvancingFrontCGAL(PointsDir; radius_ratio_bound=5, beta=0.52) -> String

Reconstruct a triangulated surface from the points in the `.xyz` file
`PointsDir`. Writes `AdvancingFrontMeshed.off` in the current directory and
returns its path.
"""
function AdvancingFrontCGAL(PointsDir; radius_ratio_bound = 5, beta = 0.52)
    out = joinpath(pwd(), "AdvancingFrontMeshed.off")
    run_tool("reconstruction_surface_mesh", [PointsDir, radius_ratio_bound, beta], out)
end

"""
    PolygonRemeshingCGAL(SurfaceDir, target_edge_length) -> String

Isotropically remesh the triangle mesh in the `.off` file `SurfaceDir`.
Writes `IsotropicRemeshing.off` in the current directory and returns its path.
"""
function PolygonRemeshingCGAL(SurfaceDir, target_edge_length)
    out = joinpath(pwd(), "IsotropicRemeshing.off")
    run_tool("isotropic_remeshing_example", [SurfaceDir, target_edge_length], out)
end

"""
    PolygonRemeshingPatchCGAL(SurfaceDir, TriNumbersTxtDir, target_edge_length) -> String

Isotropically remesh only the triangles listed (1-based, one per line) in the
text file `TriNumbersTxtDir`. Writes `IsotropicRemeshingPatch.off` in the
current directory and returns its path.
"""
function PolygonRemeshingPatchCGAL(SurfaceDir, TriNumbersTxtDir, target_edge_length)
    out = joinpath(pwd(), "IsotropicRemeshingPatch.off")
    run_tool("isotropic_remeshing_of_patch_example",
             [SurfaceDir, target_edge_length, TriNumbersTxtDir], out)
end

"""
    GradedRemeshingCGAL(SurfaceDir, h, hf; growth=1.3, iterations=8, ProtectFront=false,
                        FixedVerticesTxt="", band=0.0, smooth=10) -> String

Isotropically remesh the triangle mesh in the `.off` file `SurfaceDir` with an
edge length that is `hf` at the mesh border (the crack front) and grows by the
factor `growth` per row of triangles, up to `h` away from the front:
`s(x) = min(h, hf + c*max(0, d(x)-band))`, `c = 2(growth-1)/√3`, with `d(x)` the
distance to the front. New vertices are put back onto the input surface.

- `ProtectFront=true`: border edges are kept exactly as given (use when the front
  has already been resampled at spacing `hf`); otherwise front vertices are added
  or removed by halving edges and slide along the input front.
- `FixedVerticesTxt`: text file of vertex numbers (1-based, one per line) that
  must not be moved or removed, e.g. hand-placed rows next to the front.
- `band`: distance from the front within which the size stays `hf`.
- `smooth`: iterations of angle smoothing after remeshing (0 = none).

Writes `GradedRemeshing.off` in the current directory and returns its path.
"""
function GradedRemeshingCGAL(SurfaceDir, h, hf; growth = 1.3, iterations = 8, ProtectFront = false,
                             FixedVerticesTxt = "", band = 0.0, smooth = 10)
    out = joinpath(pwd(), "GradedRemeshing.off")
    # the tool reads 0-based vertex numbers
    fixed = "-"
    if !isempty(FixedVerticesTxt)
        fixed = joinpath(pwd(), "GradedRemeshingFixed0.txt")
        ids = [parse(Int, l) - 1 for l in eachline(FixedVerticesTxt) if !isempty(strip(l))]
        open(io -> foreach(i -> println(io, i), ids), fixed, "w")
    end
    run_tool("graded_remeshing",
             [SurfaceDir, h, hf, growth, iterations, Int(ProtectFront), fixed, band, smooth], out)
end

"""
    GradedRemeshingPatchCGAL(SurfaceDir, TriNumbersTxtDir, h, hf; growth=1.3, iterations=8,
                             FixedVerticesTxt="", band=0.0, smooth=10) -> String

Remesh only the triangles listed (1-based, one per line) in the text file
`TriNumbersTxtDir`, with the graded edge length of `GradedRemeshingCGAL` (`hf` at the
mesh border, the crack front, growing by `growth` per row up to `h`; `h == hf` gives a
uniform length). Unlike `PolygonRemeshingPatchCGAL`, the patch border and the mesh border
are protected: never split, collapsed or moved, their vertices held fixed. So every
triangle outside the patch comes back exactly as it was and the remeshed patch stitches
to it, and the front is kept exactly.

- The front must already be sampled at about `hf` (edges longer than 4/3 `hf` are an
  error). Where the patch border is longer than 4/3 of the target length there (CGAL's
  limit for protected edges), the patch is grown inwards across that edge until it is not;
  a note is printed to stderr.
- `FixedVerticesTxt`: text file of further vertex numbers (1-based, one per line) that
  must not be moved or removed.
- `band`, `smooth`, `iterations`: as `GradedRemeshingCGAL` (angle smoothing is applied to
  the patch triangles only).

- `ReferenceSegmentsTxt`: text file of segments `x1 y1 z1 x2 y2 z2` (one per line) to grade
  the target length from INSTEAD of the mesh border: `hf` at them, growing by `growth` per row
  away from them up to `h` (e.g. a crack's edges projected onto a surface above it). Needs
  CGAL tools release `cgal-tools-v6` on.

Writes `GradedRemeshingPatch.off` (the whole mesh) in the current directory and returns
its path. Needs the `graded_remeshing_of_patch` tool (CGAL tools release `cgal-tools-v4`
on).
"""
function GradedRemeshingPatchCGAL(SurfaceDir, TriNumbersTxtDir, h, hf; growth = 1.3, iterations = 8,
                                  FixedVerticesTxt = "", band = 0.0, smooth = 10, ReferenceSegmentsTxt = "")
    out = joinpath(pwd(), "GradedRemeshingPatch.off")
    # the tool reads 0-based vertex numbers
    fixed = "-"
    if !isempty(FixedVerticesTxt)
        fixed = joinpath(pwd(), "GradedRemeshingPatchFixed0.txt")
        ids = [parse(Int, l) - 1 for l in eachline(FixedVerticesTxt) if !isempty(strip(l))]
        open(io -> foreach(i -> println(io, i), ids), fixed, "w")
    end
    args = Any[SurfaceDir, h, hf, TriNumbersTxtDir, growth, iterations, fixed, band, smooth]
    isempty(ReferenceSegmentsTxt) || push!(args, ReferenceSegmentsTxt)     # older tools (cgal-tools-v5 and before) lack it
    run_tool("graded_remeshing_of_patch", args, out)
end

"""
    ConnectedComponentsCGAL(SurfaceDir) -> String

Label the face-connected components of the mesh in `SurfaceDir`. Writes
`ConnectedComponents.txt` (one 0-based component id per triangle) in the
current directory and returns its path.
"""
function ConnectedComponentsCGAL(SurfaceDir)
    out = joinpath(pwd(), "ConnectedComponents.txt")
    run_tool("connected_components_example", [SurfaceDir], out)
end

"""
    Compile_CGAL_Meshing_Functions()

No longer needed: the CGAL tools are downloaded prebuilt when BuildCGAL is
installed. Kept so older scripts still run; it just reports where the tools are.
"""
function Compile_CGAL_Meshing_Functions()
    dir = tools_dir()
    @info "BuildCGAL no longer compiles anything; using the prebuilt CGAL tools in $dir"
    return dir
end

end # module

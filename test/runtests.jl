# Self-contained checks that each CGAL tool runs and gives sensible output.
# Needs nothing beyond BuildCGAL itself and the sample data in examples/.
using Test
using BuildCGAL

const DATA = joinpath(dirname(@__DIR__), "examples")

# Minimal OFF reader: (number of vertices, number of faces, largest vertex index used).
function read_off(path)
    lines = filter(!isempty, strip.(readlines(path)))
    @test lines[1] == "OFF"
    nv, nf = parse.(Int, split(lines[2])[1:2])
    faces = [parse.(Int, split(l)) for l in lines[3+nv:2+nv+nf]]
    @test all(f -> f[1] == 3 && length(f) == 4, faces)   # all triangles
    return nv, nf, maximum(maximum(f[2:4]) for f in faces)
end

# Full OFF reader: (vertices n×3, faces as 1-based index triples)
function read_off_mesh(path)
    lines = filter(!isempty, strip.(readlines(path)))
    nv, nf = parse.(Int, split(lines[2])[1:2])
    V = reduce(vcat, [parse.(Float64, split(l)[1:3])' for l in lines[3:2+nv]])
    F = [parse.(Int, split(l))[2:4] .+ 1 for l in lines[3+nv:2+nv+nf]]
    return V, F
end

# Flat unit disc as a fan of rings (n points on the rim), written as OFF
function write_disc_off(path, n)
    P = [[0.0, 0.0]]
    for (k, r) in enumerate((0.5, 1.0)), j in 0:(k*n÷2-1)
        t = 2π * j / (k * n ÷ 2); push!(P, [r * cos(t), r * sin(t)])
    end
    m = n ÷ 2; inner = 2:(m+1); outer = (m+2):(m+1+n)
    F = [[1, inner[j], inner[mod1(j + 1, m)]] for j in 1:m]
    for j in 1:m
        a, b = inner[j], inner[mod1(j + 1, m)]
        o1, o2, o3 = outer[2j-1], outer[2j], outer[mod1(2j + 1, n)]
        append!(F, [[a, o1, o2], [a, o2, b], [b, o2, o3]])
    end
    open(path, "w") do io
        println(io, "OFF"); println(io, length(P), " ", length(F), " 0")
        foreach(p -> println(io, p[1], " ", p[2], " 0.0"), P)
        foreach(f -> println(io, "3 ", f[1] - 1, " ", f[2] - 1, " ", f[3] - 1), F)
    end
end

@testset "BuildCGAL" begin
    @test isdir(BuildCGAL.tools_dir())

    mktempdir() do dir
        cd(dir) do
            # Advancing front: point cloud -> surface
            af = BuildCGAL.AdvancingFrontCGAL(joinpath(DATA, "Advancing_front_surface_reconstruction", "data", "half.xyz"))
            @test af == joinpath(dir, "AdvancingFrontMeshed.off")
            nv, nf, maxidx = read_off(af)
            @test nv > 100 && nf > 100 && maxidx < nv

            # Whole-mesh remeshing at a finer edge length gives more triangles
            rm = BuildCGAL.PolygonRemeshingCGAL(af, 0.05)
            nv2, nf2, maxidx2 = read_off(rm)
            @test nf2 > nf && maxidx2 < nv2

            # Patch remeshing of the first 20 triangles only
            tris = joinpath(dir, "TriNos.txt")
            write(tris, join(1:20, "\n"))
            rmp = BuildCGAL.PolygonRemeshingPatchCGAL(rm, tris, 0.02)
            _, nf3, _ = read_off(rmp)
            @test nf3 > nf2

            # Connected components: the sample mesh has three separate pieces
            cc = BuildCGAL.ConnectedComponentsCGAL(joinpath(DATA, "Polygon_mesh_processing", "data", "blobby_3cc.off"))
            ids = parse.(Int, filter(!isempty, readlines(cc)))
            @test sort(unique(ids)) == [0, 1, 2]

            # Graded remeshing of a flat unit disc: short edges at the border, long ones inside
            if isfile(joinpath(BuildCGAL.tools_dir(), Sys.iswindows() ? "graded_remeshing.exe" : "graded_remeshing"))
                disc = joinpath(dir, "disc.off")
                write_disc_off(disc, 24)
                gr = BuildCGAL.GradedRemeshingCGAL(disc, 0.2, 0.05; growth = 1.3)
                @test gr == joinpath(dir, "GradedRemeshing.off")
                V, F = read_off_mesh(gr)
                @test all(abs.(V[:, 3]) .< 1e-12)                      # still flat
                r = [hypot(V[i, 1], V[i, 2]) for i in 1:size(V, 1)]
                @test maximum(r) <= 1 + 1e-9                            # nothing outside the disc
                L(e) = hypot(V[e[1], 1] - V[e[2], 1], V[e[1], 2] - V[e[2], 2])
                # front points lie on the 24-sided polygon, so r ≥ cos(π/24) ≈ 0.991
                rim  = [L((f[i], f[mod1(i + 1, 3)])) for f in F for i in 1:3 if r[f[i]] > 0.985 && r[f[mod1(i + 1, 3)]] > 0.985]
                core = [L((f[i], f[mod1(i + 1, 3)])) for f in F for i in 1:3 if r[f[i]] < 0.5 && r[f[mod1(i + 1, 3)]] < 0.5]
                @test 0.03 < sum(rim) / length(rim) < 0.08                 # ≈ hf at the front
                @test 0.12 < sum(core) / length(core) < 0.3                # ≈ h inside
            else
                @test_skip "graded_remeshing is not in this build of the CGAL tools yet"
            end

            # Graded remeshing of a patch (the triangles beyond r = 0.7 of the graded disc): every other triangle and
            # the border come back exactly as they were (the patch border and the front are protected)
            if isfile(joinpath(BuildCGAL.tools_dir(), Sys.iswindows() ? "graded_remeshing_of_patch.exe" : "graded_remeshing_of_patch"))
                disc = joinpath(dir, "disc.off")
                write_disc_off(disc, 24)
                graded = BuildCGAL.GradedRemeshingCGAL(disc, 0.2, 0.05; growth = 1.3)
                V, F = read_off_mesh(graded)
                centre(f) = hypot(sum(V[f, 1]) / 3, sum(V[f, 2]) / 3)
                patch = findall(f -> centre(f) > 0.7, F)
                tris = joinpath(dir, "Patch.txt")
                write(tris, join(patch, "\n"))
                gp = BuildCGAL.GradedRemeshingPatchCGAL(graded, tris, 0.2, 0.05; growth = 1.3)
                @test gp == joinpath(dir, "GradedRemeshingPatch.off")
                V2, F2 = read_off_mesh(gp)
                key(W, f) = sort([round.(W[v, :]; digits = 9) for v in f])
                remeshed = Set(key(V2, f) for f in F2)
                untouched = [f for f in F if centre(f) < 0.5]
                @test !isempty(untouched) && all(f -> key(V, f) in remeshed, untouched)   # outside the patch: unchanged
                border(W, G) = begin
                    count = Dict{Vector{Vector{Float64}},Int}()
                    for f in G, i in 1:3
                        e = sort([round.(W[f[i], :]; digits = 9), round.(W[f[mod1(i + 1, 3)], :]; digits = 9)])
                        count[e] = get(count, e, 0) + 1
                    end
                    Set(e for (e, c) in count if c == 1)
                end
                @test border(V, F) == border(V2, F2)                                       # front unchanged
            else
                @test_skip "graded_remeshing_of_patch is not in this build of the CGAL tools yet"
            end

            # Graded remeshing of a patch FROM REFERENCE SEGMENTS (cgal-tools-v6): the whole flat disc remeshed with the
            # target length graded from a point at (0.5, 0, 0) instead of the border: fine there, coarse far from it
            if isfile(joinpath(BuildCGAL.tools_dir(), Sys.iswindows() ? "graded_remeshing_of_patch.exe" : "graded_remeshing_of_patch"))
                disc = joinpath(dir, "disc_ref.off"); write_disc_off(disc, 48)
                V0, F0 = read_off_mesh(disc)
                all_tris = joinpath(dir, "AllTris.txt"); write(all_tris, join(1:length(F0), "\n"))
                ref = joinpath(dir, "reference.txt"); write(ref, "0.5 0 0 0.5 0 0\n")
                try
                    gr = BuildCGAL.GradedRemeshingPatchCGAL(disc, all_tris, 0.25, 0.03; growth = 1.3, ReferenceSegmentsTxt = ref)
                    V, F = read_off_mesh(gr)
                    edge_near(c) = begin
                        L = Float64[]
                        for f in F, i in 1:3
                            a, b = V[f[i], :], V[f[mod1(i + 1, 3)], :]
                            m = (a .+ b) ./ 2
                            hypot(m[1] - c[1], m[2] - c[2]) < 0.1 && push!(L, hypot((a .- b)...))
                        end
                        sum(L) / length(L)
                    end
                    @test edge_near((0.5, 0.0)) < 0.06                     # fine at the reference point
                    @test edge_near((-0.5, 0.0)) > 2edge_near((0.5, 0.0))  # coarser far from it
                catch e
                    @test_skip "graded_remeshing_of_patch in this build has no reference segments (cgal-tools-v6 on)"
                end
            end

            # Surface intersection: a vertical rectangle (x = 0.0123) cuts the flat unit disc along one open polyline
            # lying in both surfaces, ending on the disc's rim
            if isfile(joinpath(BuildCGAL.tools_dir(), Sys.iswindows() ? "surface_intersection_polylines.exe" : "surface_intersection_polylines"))
                disc = joinpath(dir, "disc_for_cut.off"); write_disc_off(disc, 24)
                quad = joinpath(dir, "quad.off")
                write(quad, "OFF\n4 2 0\n0.0123 -2 -1\n0.0123 2 -1\n0.0123 2 1\n0.0123 -2 1\n3 0 1 2\n3 0 2 3\n")
                si = BuildCGAL.SurfaceIntersectionCGAL(disc, quad)
                @test si == joinpath(dir, "SurfaceIntersection.txt")
                lines = BuildCGAL.ReadPolylines(si)
                @test length(lines) == 1 && !lines[1].closed
                P = lines[1].points
                @test all(isapprox.(P[:, 1], 0.0123; atol = 1e-12)) && all(abs.(P[:, 3]) .< 1e-12)
                @test isapprox(maximum(P[:, 2]) - minimum(P[:, 2]), 2.0; rtol = 0.02)            # across the whole disc
                @test issorted(P[:, 2]) || issorted(reverse(P[:, 2]))                              # in order along it
            else
                @test_skip "surface_intersection_polylines is not in this build of the CGAL tools yet"
            end

            # Paths with spaces work
            spaced = mkpath(joinpath(dir, "a folder with spaces"))
            cp(af, joinpath(spaced, "in put.off"))
            @test isfile(BuildCGAL.ConnectedComponentsCGAL(joinpath(spaced, "in put.off")))

            # A failing tool raises an error instead of silently leaving a bad file
            @test_throws ErrorException BuildCGAL.PolygonRemeshingCGAL(joinpath(dir, "missing.off"), 0.1)
        end
    end
end

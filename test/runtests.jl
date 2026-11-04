using DBFTables
using Test
using Tables
using DataFrames
using Dates

#-----------------------------------------------------------------------------# setup
df = DataFrame(
    a = [1,2,3],
    b = ["one", "two", "three"],
    c = [true, true, false],
    d = [today() + Day(i) for i in 1:3],
    e = 1.0:3.0,
    f = ["😄", "∱", "∫eˣ123"]
)

# Same as above but with missings
df2 = vcat(df, DataFrame([missing missing missing missing missing missing], names(df)))

# `df2` as a DBFTables.Table
dbf = DBFTables.Table(DBFTables.write(tempname(), df2))

# `dbf` after write/read roundtrip
dbf2 = DBFTables.Table(DBFTables.write(tempname(), dbf))

# Check that data survives a write/read roundtrip
function roundtrip(t)
    path = DBFTables.write(tempname(), t)
    t2 = DBFTables.Table(path)
    isequal(DataFrame(t), DataFrame(t2))
end

#-----------------------------------------------------------------------------# tests
@testset "DBFTables" begin
    @testset "DBFTables.Table roundtrip" begin
        @test Tables.schema(df2) == Tables.schema(dbf)
        @test Tables.schema(dbf) == Tables.schema(dbf2)
        @test isequal(NamedTuple.(dbf), NamedTuple.(dbf2))

        @test DBFTables.isdeleted(dbf2) isa BitVector
        @test all(.!DBFTables.isdeleted(dbf2))
        @test !DBFTables.isdeleted(dbf2, 3)

        @test ismissing(dbf2.a[end])
    end

    @testset "Tables.jl roundtrips" begin
        @test roundtrip(df)
        @test roundtrip(df2)
        @test roundtrip(dbf)
        @test roundtrip([(x=Float32(1), y=1), (x=Float32(2), y=2), (x=missing, y=3)])
        @test roundtrip([(x=true, y="test"), (x=missing, y=missing)])
        @test roundtrip([(x=today(), y=missing), (x=missing, y=today())])
        @test roundtrip([(; x=1.0), (; x=missing)])
        @test roundtrip([(; x=missing), (; x=missing)])
        # zero rows
        @test roundtrip(df[1:0, :])
        @test size(DBFTables.Table(DBFTables.write(tempname(), df[1:0, :]))) == (0, 6)

        @test_warn "No DBF type associated with Julia type Vector{Float64}" DBFTables.write(tempname(), [(; x = rand(5))])
        @test_throws Exception DBFTables.write(tempname(), [(; x = rand(999))])
    end

    @testset "Header" begin
        # Verify that Header survives write/read roundtrip
        h, h2 = getfield(dbf, :header), getfield(dbf2, :header)
        for name in fieldnames(DBFTables.Header)
            @test getfield(h, name) == getfield(h2, name)
        end
    end

    @testset "Write a DBFTables.Table as it is" begin
        path = DBFTables.write(tempname(), df2)
        @test read(DBFTables.write(tempname(), DBFTables.Table(path))) == read(path)

        # Visual FoxPro files have a 263 byte backlink area at the end of the header
        h = getfield(dbf, :header)
        foxpro = DBFTables.Header(h.version, h.last_update, h.records, h.hsize + 263, h.rsize,
            h.incomplete, h.encrypted, h.mdx, h.lang_id, h.fields, h.fieldcolumns)
        t = DBFTables.Table(foxpro, getfield(dbf, :data), getfield(dbf, :strings))
        t2 = DBFTables.Table(DBFTables.write(tempname(), t))
        @test getfield(t2, :header).hsize == foxpro.hsize
        @test isequal(DataFrame(t2), DataFrame(dbf))
    end

    @testset "show" begin
        str = """
        DBFTables.Table with 4 rows and 6 columns
        Tables.Schema:
         :a  Union{Missing, $Int}
         :b  Union{Missing, String}
         :c  Union{Missing, Bool}
         :d  Union{Missing, Date}
         :e  Union{Missing, Float64}
         :f  Union{Missing, String}
        """
        @test sprint(show, dbf) == str
    end

    @testset "iterate and other Base methods" begin
        @test size(dbf) == size(df2)
        @test size(dbf, 1) == size(df2, 1)
        @test size(dbf, 2) == size(df2, 2)
        for row in dbf
            @test_throws ArgumentError row.nonexistent_field
            @test length(row) == length('a':'f')
            @test size(row) == (length(row), )
            @test size(row, 1) == length(row)
            @test propertynames(row) == Symbol.('a':'f')
            for prop in propertynames(row)
                @test getproperty(row, prop) isa Any # dummy test to ensure no error is thrown
            end
        end

        @test sum(1 for row in dbf) === 4
        @test sum(1 for cell in first(dbf)) === 6
    end

    @testset "Tables.subset" begin
        sub = Tables.subset(dbf, [3, 1])
        @test sub isa DBFTables.Table
        @test size(sub) == (2, 6)
        @test isequal(sub.b, ["three", "one"])
        @test isequal(DataFrame(Tables.subset(dbf, [true, false, false, true])), DataFrame(dbf)[[1, 4], :])
        @test isequal(DataFrame(Tables.subset(dbf, :)), DataFrame(dbf))
        @test isequal(NamedTuple(Tables.subset(dbf, 2)), NamedTuple(collect(dbf)[2]))
        @test_throws BoundsError Tables.subset(dbf, [5])
        @test roundtrip(sub)
    end

    @testset "Numeric 20-character Limit Nonsense" begin
        big = BigInt(99999_99999_99999_99999)
        @test DBFTables.dbf_value(Val('N'), 0x01, big) == string(big)
        @test_throws Exception DBFTables.dbf_value(Val('N'), 0x01, big + 1)

        negbig = -BigInt(99999_99999_99999_9999)  # one less digit for the minus sign
        @test DBFTables.dbf_value(Val('N'), 0x01, negbig) == string(negbig)
        @test_throws Exception DBFTables.dbf_value(Val('N'), 0x01, negbig - 1)

        @test_warn "DBF limitation" DBFTables.dbf_value(Val('N'), 0x01, prevfloat(Inf))
        @test_warn "DBF limitation" DBFTables.dbf_value(Val('N'), 0x01, nextfloat(-Inf))
    end

    @testset "Column access with known types" begin
        @test propertynames(dbf) isa Vector{Symbol}
        @test DBFTables.julia_type('N', 0x01) === Float64
        @test (@test_warn "Unknown DBF type code" DBFTables.julia_type('X', 0x00)) === String

        # `withcolumn` passes a concretely typed column, so the result type is inferred
        @test DBFTables.withcolumn(identity, dbf, :e) isa Vector{Union{Float64, Missing}}
        @test isequal(DBFTables.withcolumn(identity, dbf, :b), dbf.b)
        @test @inferred(DBFTables.withcolumn(length, dbf, :d)) == 4
        @test DBFTables.withcolumn(column -> count(ismissing, column), dbf, 1) == 1
        @test_throws ArgumentError DBFTables.withcolumn(identity, dbf, :nonexistent)

        # typed access from the Tables.jl interface
        i = Tables.columnindex(dbf, :e)
        @test i == 5
        @test Tables.columnindex(dbf, :nonexistent) == 0
        @test isequal(@inferred(Tables.getcolumn(dbf, Union{Float64, Missing}, i, :e)), dbf.e)
        @test_throws ArgumentError Tables.getcolumn(dbf, Union{Int, Missing}, i, :e)
    end
end

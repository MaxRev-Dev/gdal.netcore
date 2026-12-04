using MaxRev.Gdal.Core;
using OSGeo.GDAL;
using OSGeo.OGR;
using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Runtime.InteropServices;
using Xunit;
using Xunit.Abstractions;

namespace GdalCore_XUnit
{
    [Collection("Sequential")]
    public class CommonTests
    {
        private readonly ITestOutputHelper _outputHelper;

        public CommonTests(ITestOutputHelper outputHelper)
        {
            _outputHelper = outputHelper;
            GdalBase.ConfigureAll();
        }

        [Fact]
        public void Windows_VsiCurlHttps_UsesSystemCertificateStore()
        {
            if (!OperatingSystem.IsWindows())
            {
                _outputHelper.WriteLine("Skipped: Windows-only check");
                return;
            }

            using var dataset = Gdal.Open("/vsicurl/https://cdn.proj.org/us_noaa_uthpgn.tif", Access.GA_ReadOnly);

            Assert.NotNull(dataset);
            Assert.Equal(33, dataset.RasterXSize);
            Assert.Equal(29, dataset.RasterYSize);
            Assert.Equal(2, dataset.RasterCount);
        }

        [Theory]
        [MemberData(nameof(RasterDriversInCurrentVersion), DisableDiscoveryEnumeration = true)]
        public void AllRasterDriversAvailable(string driver)
        {
            var driverByName = Gdal.GetDriverByName(driver);
            _outputHelper.WriteLine(
                driverByName != default ? $"{driver} loaded successfully" : $"Failed to load {driver}");
            Assert.NotNull(driverByName);
        }

        [Theory]
        [MemberData(nameof(VectorDriversInCurrentVersion), DisableDiscoveryEnumeration = true)]
        public void AllVectorDriversAvailable(string driver)
        {
            var driverByName = Ogr.GetDriverByName(driver);
            _outputHelper.WriteLine(
                driverByName != default ? $"{driver} loaded successfully" : $"Failed to load {driver}");
            Assert.NotNull(driverByName);
        }

        [Theory]
        [MemberData(nameof(ValidTestData), DisableDiscoveryEnumeration = true)]
        public void GetProjString(string file)
        {
            using var dataset = Gdal.Open(file, Access.GA_ReadOnly);

            string wkt = dataset.GetProjection();

            using var spatialReference = new OSGeo.OSR.SpatialReference(wkt);

            spatialReference.ExportToProj4(out string projString);

            Assert.False(string.IsNullOrWhiteSpace(projString));
        }


        [Theory]
        [MemberData(nameof(ValidTestData), DisableDiscoveryEnumeration = true)]
        public void GetGdalInfoRaster(string file)
        {
            using var inputDataset = Gdal.Open(file, Access.GA_ReadOnly);

            var info = Gdal.GDALInfo(inputDataset, new GDALInfoOptions(null));

            Assert.NotNull(info);
        }


        [Theory]
        [MemberData(nameof(ValidTestDataVector), DisableDiscoveryEnumeration = true)]
        public void GetGdalInfoVector(string file)
        {
            var f = OSGeo.OGR.Ogr.Open(file, 0);

            Assert.NotNull(f);

            for (var i = 0; i < f.GetLayerCount(); i++)
            {
                Assert.NotNull(f.GetLayerByIndex(i));
            }
        }

        [Fact]
        public void GdalDoesNotFailOnMakeValid()
        {
            var wkt = _staticWkt;
            var geom = Geometry.CreateFromWkt(wkt);
            Assert.False(geom.IsValid());
            var valid = geom.MakeValid(null);
            Assert.True(valid.IsValid());
        }

        [Theory]
        [MemberData(nameof(ValidTestDataVector), DisableDiscoveryEnumeration = true)]
        public void ConvertShapeToParquet(string shapefile)
        {
            using var ds = Gdal.OpenEx(shapefile, 0, null, null, null);
            var targetPath = Extensions.GetTestDataFolder("samples-vector-parquet");
            Directory.CreateDirectory(targetPath);
            var targetPathDs = Path.Combine(targetPath,
                Path.GetFileNameWithoutExtension(shapefile) + "-generated.parquet");
            var options = new GDALVectorTranslateOptions(new[] { "-f", "Parquet", "-nlt", "PROMOTE_TO_MULTI" });
            using var copy = Gdal.wrapper_GDALVectorTranslateDestName(targetPathDs, ds, options, null, null);
            Assert.NotNull(copy);
            Assert.True(File.Exists(targetPathDs));
        }

        [Theory]
        [MemberData(nameof(ValidTestDataVector), DisableDiscoveryEnumeration = true)]
        public void ConvertShapeToArrow(string shapefile)
        { 
            using var ds = Gdal.OpenEx(shapefile, 0, null, null, null);
            var targetPath = Extensions.GetTestDataFolder("samples-vector-arrow");
            Directory.CreateDirectory(targetPath);
            var targetPathDs = Path.Combine(targetPath,
                Path.GetFileNameWithoutExtension(shapefile) + "-generated.arrow");
            var options = new GDALVectorTranslateOptions(new[] { "-f", "Arrow", "-nlt", "PROMOTE_TO_MULTI" });
            using var copy = Gdal.wrapper_GDALVectorTranslateDestName(targetPathDs, ds, options, null, null);
            Assert.NotNull(copy);
            Assert.True(File.Exists(targetPathDs));
        }

        [Theory]
        [MemberData(nameof(ValidTestDataVectorParquet), DisableDiscoveryEnumeration = true)]
        public void GetGdalInfoVectorParquet(string file)
        {
            using var f = Ogr.Open(file, 0);
            Assert.NotNull(f);
            for (var i = 0; i < f.GetLayerCount(); i++)
            {
                Assert.NotNull(f.GetLayerByIndex(i));
            }
        }

        [Theory]
        [MemberData(nameof(ValidTestDataVectorArrow), DisableDiscoveryEnumeration = true)]
        public void GetGdalInfoVectorArrow(string file)
        {
            using var f = Ogr.Open(file, 0);
            Assert.NotNull(f);
            for (var i = 0; i < f.GetLayerCount(); i++)
            {
                Assert.NotNull(f.GetLayerByIndex(i));
            }
        }

        private static string _staticWkt =
                "POLYGON((8.39475541866082 18.208975124406155,24.390849168660818 39.41962323304138,43.19944291866082 27.430752179449893,3.9123335436608198 22.736137385695233,8.39475541866082 18.208975124406155))";

        public static IEnumerable<object[]> ValidTestData
        {
            get
            {
                var names = Directory.EnumerateFiles(Extensions.GetTestDataFolder("samples-raster"), "*_valid.tif");
                return names.Select(x => new[] { x });
            }
        }

        internal static string GetEnvRID()
        {
            var isArm = RuntimeInformation.ProcessArchitecture is Architecture.Arm64;
            if (File.Exists(@"/System/Library/CoreServices/SystemVersion.plist"))
            {
                return isArm ? "osx-arm64" : "osx-x64";
            }

            return Environment.OSVersion.Platform switch
            {
                PlatformID.Unix => isArm ? "unix-arm64" : "unix-x64",
                PlatformID.Win32NT => "win",
                _ => throw new PlatformNotSupportedException(),
            };
        }

        public static IEnumerable<object[]> RasterDriversInCurrentVersion
        {
            get => GetDriverNamesFromFormatFile("raster");
        }

        public static IEnumerable<object[]> VectorDriversInCurrentVersion
        {
            get => GetDriverNamesFromFormatFile("vector");
        }

        private static IEnumerable<object[]> GetDriverNamesFromFormatFile(string type)
        {
            var folder = Extensions.GetTestDataFolder("../gdal-formats");
            var rid = GetEnvRID();
            var ridTrimmed = rid.Contains('-') ? rid.Substring(0, rid.IndexOf('-')) : rid;

            var ciFolder = Path.Combine(folder, $"formats-{rid}");
            // check if the folder exists in CI environment
            if (!Directory.Exists(ciFolder))
            {
                ciFolder = folder; // fallback to the default path
            }

            var file = Path.Combine(ciFolder, $"gdal-formats-{ridTrimmed}-{type}.txt");
            if (!File.Exists(file))
            {
                throw new FileNotFoundException($"File not found: {file}");
            }

            var formats = File.ReadAllLines(file)
                .Where(x => x.Contains(type))
                .Select(x => x[..x.IndexOf('-')].Trim())
                .Where(x => !string.IsNullOrWhiteSpace(x))
                .Distinct()
                .Select(x => new[] { x });

            return formats;
        }

        public static IEnumerable<object[]> ValidTestDataVector
        {
            get
            {
                var names = Directory.EnumerateFiles(Extensions.GetTestDataFolder("samples-vector"), "*.shp");
                return names.Select(x => new[] { x });
            }
        }

        public static IEnumerable<object[]> ValidTestDataVectorParquet
        {
            get
            {
                var names = Directory.EnumerateFiles(Extensions.GetTestDataFolder("samples-vector-parquet"), "*.parquet");
                return names.Select(x => new[] { x });
            }
        }

        public static IEnumerable<object[]> ValidTestDataVectorArrow
        {
            get
            {
                var names = Directory.EnumerateFiles(Extensions.GetTestDataFolder("samples-vector-arrow"), "*.arrow");
                return names.Select(x => new[] { x });
            }
        }
    }
}

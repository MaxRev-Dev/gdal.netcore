using MaxRev.Gdal.Core;
using OSGeo.OGR;
using OSGeo.OSR;
using System;
using System.IO;
using Xunit;

namespace GdalCore_XUnit
{
    [Collection("Sequential")]
    public class SpatialiteWindowsTests
    {
        public SpatialiteWindowsTests()
        {
            GdalBase.ConfigureAll();
        }

        [Fact]
        public void Sqlite_UsesSpatialiteAndGdalProjDatabase_Windows()
        {
            using var driver = Ogr.GetDriverByName("SQLite");
            Assert.NotNull(driver);
            using var source = driver.CreateDataSource(":memory:", new[] { "SPATIALITE=YES", "INIT_WITH_EPSG=NO" });
            Assert.NotNull(source);

            using var result = source.ExecuteSQL("SELECT spatialite_version(), PROJ_GetDatabasePath()", null, "SQLITE");
            Assert.NotNull(result);
            try
            {
                using var row = result.GetNextFeature();
                Assert.NotNull(row);
                Assert.True(Version.TryParse(row.GetFieldAsString(0), out _));

                var expected = Path.GetFullPath(Path.Combine(Osr.GetPROJSearchPaths()[0], "proj.db"));
                var database = row.GetFieldAsString(1);
                Assert.True(File.Exists(expected), $"Missing packaged PROJ database at {expected}");
                Assert.False(string.IsNullOrEmpty(database));
                Assert.Equal(expected, Path.GetFullPath(database), ignoreCase: true);
            }
            finally
            {
                source.ReleaseResultSet(result);
            }
        }

        [Fact]
        public void Xls_ReadsWorkbookThroughFreeXL_Windows()
        {
            using var driver = Ogr.GetDriverByName("XLS");
            Assert.NotNull(driver);
            var path = Path.Combine(AppContext.BaseDirectory, "samples-vector", "freexl.xls");
            using var source = driver.Open(path, 0);
            Assert.NotNull(source);
            Assert.Equal(1, source.GetLayerCount());
            using var sheet = source.GetLayerByIndex(0);
            Assert.Equal("Cities", sheet.GetName());
            Assert.Equal(2, sheet.GetFeatureCount(1));

            using var first = sheet.GetNextFeature();
            Assert.NotNull(first);
            Assert.Equal("Kyiv", first.GetFieldAsString("City"));
            Assert.Equal(42, first.GetFieldAsInteger("Value"));

            using var second = sheet.GetNextFeature();
            Assert.NotNull(second);
            Assert.Equal("Lviv", second.GetFieldAsString("City"));
            Assert.Equal(17, second.GetFieldAsInteger("Value"));
        }
    }
}

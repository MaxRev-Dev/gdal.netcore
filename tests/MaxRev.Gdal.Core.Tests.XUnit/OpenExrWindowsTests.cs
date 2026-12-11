using MaxRev.Gdal.Core;
using OSGeo.GDAL;
using System;
using System.IO;
using Xunit;

namespace GdalCore_XUnit
{
    [Collection("Sequential")]
    public class OpenExrWindowsTests
    {
        public OpenExrWindowsTests()
        {
            GdalBase.ConfigureAll();
        }

        [Fact]
        public void OpenExr_Float32RoundTrip_Windows()
        {
            var path = Path.Combine(Path.GetTempPath(), $"gdal-{Guid.NewGuid():N}.exr");
            const int width = 3;
            const int height = 2;
            var expected = new[] { -2.5f, 0f, 0.125f, 0.1f, 16f, 100000f };

            try
            {
                using var exr = Gdal.GetDriverByName("EXR");
                Assert.NotNull(exr);
                using var memory = Gdal.GetDriverByName("MEM");
                using var source = memory.Create("", width, height, 1, DataType.GDT_Float32, null);
                Assert.NotNull(source);
                using (var band = source.GetRasterBand(1))
                {
                    Assert.Equal(CPLErr.CE_None, band.WriteRaster(0, 0, width, height, expected, width, height, 0, 0));
                }

                using (var copy = exr.CreateCopy(path, source, 1,
                    new[] { "PIXEL_TYPE=FLOAT", "COMPRESS=ZIP" }, null, null))
                {
                    Assert.NotNull(copy);
                }

                using var reopened = Gdal.Open(path, Access.GA_ReadOnly);
                Assert.NotNull(reopened);
                using var driver = reopened.GetDriver();
                Assert.Equal("EXR", driver.ShortName);
                Assert.Equal(width, reopened.RasterXSize);
                Assert.Equal(height, reopened.RasterYSize);
                Assert.Equal(1, reopened.RasterCount);
                using var decoded = reopened.GetRasterBand(1);
                Assert.Equal(DataType.GDT_Float32, decoded.DataType);
                var actual = new float[expected.Length];
                Assert.Equal(CPLErr.CE_None, decoded.ReadRaster(0, 0, width, height, actual, width, height, 0, 0));
                Assert.Equal(expected, actual);
            }
            finally
            {
                File.Delete(path);
                File.Delete(path + ".aux.xml");
            }
        }
    }
}

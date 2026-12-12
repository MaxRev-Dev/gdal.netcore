using MaxRev.Gdal.Core;
using OSGeo.GDAL;
using System;
using System.IO;
using Xunit;

namespace GdalCore_XUnit
{
    [Collection("Sequential")]
    public class Hdf4WindowsTests
    {
        [Fact]
        public void ReadsSzipCompressedScientificDataset()
        {
            GdalBase.ConfigureAll();
            using var containerDriver = Gdal.GetDriverByName("HDF4");
            Assert.NotNull(containerDriver);

            // Generated with the HDF4 SD API as one SZIP-compressed Int16 array.
            var path = Path.Combine(AppContext.BaseDirectory, "samples-raster", "hdf4-szip.hdf");
            using var dataset = Gdal.Open($"HDF4_SDS:UNKNOWN:\"{path}\":0", Access.GA_ReadOnly);
            Assert.NotNull(dataset);
            using var imageDriver = dataset.GetDriver();
            Assert.Equal("HDF4Image", imageDriver.ShortName);
            Assert.Equal(8, dataset.RasterXSize);
            Assert.Equal(3, dataset.RasterYSize);
            Assert.Equal(1, dataset.RasterCount);

            using var band = dataset.GetRasterBand(1);
            Assert.Equal(DataType.GDT_Int16, band.DataType);
            var actual = new short[24];
            Assert.Equal(CPLErr.CE_None, band.ReadRaster(0, 0, 8, 3, actual, 8, 3, 0, 0));
            Assert.Equal(new short[]
            {
                -12, -11, -10, -9, -8, -7, -6, -5,
                -4, -3, -2, -1, 0, 1, 2, 3,
                4, 5, 6, 7, 8, 9, 10, 11
            }, actual);
        }
    }
}

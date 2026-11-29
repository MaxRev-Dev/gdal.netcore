using MaxRev.Gdal.Core;
using OSGeo.GDAL;
using Xunit;

namespace GdalCore_XUnit
{
    [Collection("Sequential")]
    public class ArchiveAndExpressionTests
    {
        public ArchiveAndExpressionTests()
        {
            GdalBase.ConfigureAll();
        }

        [Theory]
        [InlineData("/vsi7z/")]
        [InlineData("/vsirar/")]
        public void ArchiveHandlerIsRegistered(string prefix)
        {
            Assert.Contains(prefix, Gdal.GetFileSystemsPrefixes());
        }

        [Theory]
        [InlineData("")]
        [InlineData(" dialect='exprtk'")]
        public void ExpressionPixelFunctionEvaluates(string dialect)
        {
            var vrt = $@"<VRTDataset rasterXSize=""1"" rasterYSize=""1"">
  <VRTRasterBand dataType=""Float64"" band=""1"" subClass=""VRTDerivedRasterBand"">
    <PixelFunctionType>expression</PixelFunctionType>
    <PixelFunctionArguments expression=""B1 + 5""{dialect}/>
    <ArraySource>
      <Array name=""test"">
        <DataType>Float64</DataType>
        <Dimension name=""Y"" size=""1""/>
        <Dimension name=""X"" size=""1""/>
        <ConstantValue>10</ConstantValue>
      </Array>
    </ArraySource>
  </VRTRasterBand>
</VRTDataset>";
            using var dataset = Gdal.Open(vrt, Access.GA_ReadOnly);
            Assert.NotNull(dataset);
            using var band = dataset.GetRasterBand(1);
            var pixel = new double[1];
            Assert.Equal(CPLErr.CE_None, band.ReadRaster(0, 0, 1, 1, pixel, 1, 1, 0, 0));
            Assert.Equal(15.0, pixel[0]);
        }
    }
}

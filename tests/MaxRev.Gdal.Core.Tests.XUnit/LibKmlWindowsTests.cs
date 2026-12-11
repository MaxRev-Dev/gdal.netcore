using MaxRev.Gdal.Core;
using OSGeo.OGR;
using OSGeo.OSR;
using System;
using System.Collections.Generic;
using System.IO;
using Xunit;

namespace GdalCore_XUnit
{
    [Collection("Sequential")]
    public class LibKmlWindowsTests
    {
        public LibKmlWindowsTests()
        {
            GdalBase.ConfigureAll();
        }

        [Fact]
        public void LibKml_KmzRoundTrip_Windows()
        {
            var path = Path.Combine(Path.GetTempPath(), $"gdal-libkml-{Guid.NewGuid():N}.kmz");
            var expected = new Dictionary<string, (double X, double Y)>
            {
                ["First"] = (-122.5, 47.5),
                ["Second"] = (12.25, -8.75),
            };

            try
            {
                using var driver = Ogr.GetDriverByName("LIBKML");
                Assert.NotNull(driver);

                // KMZ exercises the static libkml code and its ZIP dependencies.
                using (var source = driver.CreateDataSource(path, null))
                {
                    Assert.NotNull(source);
                    using var srs = new SpatialReference(null);
                    Assert.Equal(0, srs.ImportFromEPSG(4326));
                    srs.SetAxisMappingStrategy(AxisMappingStrategy.OAMS_TRADITIONAL_GIS_ORDER);
                    using var layer = source.CreateLayer("points", srs, wkbGeometryType.wkbPoint, null);
                    Assert.NotNull(layer);
                    using var nameField = new FieldDefn("Name", FieldType.OFTString);
                    Assert.Equal(0, layer.CreateField(nameField, 0));
                    using var definition = layer.GetLayerDefn();
                    foreach (var (name, (x, y)) in expected)
                    {
                        using var feature = new Feature(definition);
                        feature.SetField("Name", name);
                        using var point = new Geometry(wkbGeometryType.wkbPoint);
                        point.AddPoint_2D(x, y);
                        Assert.Equal(0, feature.SetGeometry(point));
                        Assert.Equal(0, layer.CreateFeature(feature));
                    }
                }

                // Reopen using the same driver after closing the writer.
                using var reopened = driver.Open(path, 0);
                Assert.NotNull(reopened);
                using var decoded = reopened.GetLayerByName("points");
                Assert.NotNull(decoded);
                Assert.Equal(expected.Count, decoded.GetFeatureCount(1));

                var actual = new Dictionary<string, (double X, double Y)>();
                for (var i = 0; i < expected.Count; i++)
                {
                    using var feature = decoded.GetNextFeature();
                    Assert.NotNull(feature);
                    using var point = feature.GetGeometryRef();
                    Assert.NotNull(point);
                    // LIBKML may return a point with an implicit Z value.
                    Assert.Equal(wkbGeometryType.wkbPoint, Ogr.GT_Flatten(point.GetGeometryType()));
                    actual.Add(feature.GetFieldAsString("Name"), (point.GetX(0), point.GetY(0)));
                }

                Assert.Equal(expected.Count, actual.Count);
                foreach (var (name, coordinates) in expected)
                {
                    Assert.True(actual.TryGetValue(name, out var point), $"Missing feature {name}");
                    Assert.Equal(coordinates, point);
                }
            }
            finally
            {
                File.Delete(path);
            }
        }
    }
}

#include <stdio.h>
#include <string.h>
#include "gdal.h"
#include "ogr_srs_api.h"
#include "proj.h"
#include "cpl_vsi.h"

int main(int argc, char **argv) {
    GDALAllRegister();
    const char *version = GDALVersionInfo("RELEASE_NAME");
    const char *proj_version = proj_info().version;
    if (argc != 3 || !version || !proj_version) return 1;
    if (strcmp(version, argv[1]) || strcmp(proj_version, argv[2])) {
        fprintf(stderr, "Expected GDAL %s and PROJ %s; loaded GDAL %s and PROJ %s\n",
                argv[1], argv[2], version, proj_version);
        return 1;
    }
    OGRSpatialReferenceH srs = OSRNewSpatialReference(NULL);
    if (!srs || OSRImportFromEPSG(srs, 4326) != OGRERR_NONE) return 2;
    OSRDestroySpatialReference(srs);
    GDALDriverH driver = GDALGetDriverByName("GTiff");
    if (!driver) return 3;
    const char *path = "/vsimem/native-bundle-contract.tif";
    GDALDatasetH ds = GDALCreate(driver, path, 1, 1, 1, GDT_Byte, NULL);
    if (!ds) return 4;
    GDALClose(ds);
    ds = GDALOpen(path, GA_ReadOnly);
    if (!ds || GDALGetRasterXSize(ds) != 1) return 5;
    GDALClose(ds);
    VSIUnlink(path);
    printf("GDAL %s, PROJ %s: bundle contract passed\n", version, proj_info().version);
    return 0;
}

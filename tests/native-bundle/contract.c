#include <stdio.h>
#include <string.h>
#include "gdal.h"
#include "ogr_srs_api.h"
#include "proj.h"
#include "cpl_vsi.h"

#ifdef _WIN32
#include <stdlib.h>
#include "cpl_error.h"
#include "projapps_lib.h"

static int check_windows_proj(const char *network_url) {
    const char *missing_paths[] = {"missing-proj-data", NULL};
    const char *bundle_paths[] = {getenv("PROJ_DATA"), NULL};
    char *options[] = {"SPATIALITE=YES", "INIT_WITH_EPSG=NO", NULL};
    GDALDriverH sqlite = GDALGetDriverByName("SQLite");
    if (!sqlite || !bundle_paths[0]) return 0;

    OSRSetPROJSearchPaths(missing_paths);
    CPLPushErrorHandler(CPLQuietErrorHandler);
    GDALDatasetH ds = GDALCreate(sqlite, ":memory:", 0, 0, 0, GDT_Unknown, options);
    CPLPopErrorHandler();
    if (ds) {
        GDALClose(ds);
        fprintf(stderr, "SpatiaLite opened a different PROJ database after GDAL's lookup failed\n");
        return 0;
    }
    CPLErrorReset();
    OSRSetPROJSearchPaths(bundle_paths);
    ds = GDALCreate(sqlite, ":memory:", 0, 0, 0, GDT_Unknown, options);
    if (!ds) return 0;
    GDALClose(ds);
    printf("SpatiaLite rejected a missing GDAL PROJ database with PROJ_DATA set\n");

    PJ_CONTEXT *ctx = proj_context_create();
    if (!ctx) return 0;
    const char *layout = proj_context_get_database_metadata(ctx, "DATABASE.LAYOUT.VERSION.MAJOR");
    if (layout) printf("PROJ database layout major: %s\n", layout);
    layout = proj_context_get_database_metadata(ctx, "DATABASE.LAYOUT.VERSION.MINOR");
    if (layout) printf("PROJ database layout minor: %s\n", layout);
    int downloaded = layout &&
        proj_context_set_enable_network(ctx, 1) &&
        proj_download_file(ctx, network_url, 0, NULL, NULL);
    proj_context_destroy(ctx);
    return downloaded;
}
#endif

int main(int argc, char **argv) {
    GDALAllRegister();
    const char *version = GDALVersionInfo("RELEASE_NAME");
    const char *proj_version = proj_info().version;
#ifdef _WIN32
    if (argc != 4 || !check_windows_proj(argv[3])) return 6;
#else
    if (argc != 3) return 1;
#endif
    if (!version || !proj_version) return 1;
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

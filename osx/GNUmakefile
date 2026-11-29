include RID.opt
include ../shared/GdalCore.opt
TIMED=python3 ../shared/scripts/ci-summary.py run --times $(BUILD_ROOT)/.ci-build-times.txt --component

all:
#	install libraries with VCPKG
	@$(TIMED) 'vcpkg dependencies' -- $(MAKE) -f vcpkg-makefile || exit 1

#	install main libraries (proj,gdal)
	@$(TIMED) HDF -- $(MAKE) -f gdal-makefile hdf || exit 1
	@$(TIMED) PROJ -- $(MAKE) -f gdal-makefile proj || exit 1
	@$(TIMED) 'GDAL and SWIG bindings' -- $(MAKE) -f gdal-makefile gdal || exit 1

#	collect dynamic libraries
	@$(TIMED) Collect -- $(MAKE) -f collect-deps-makefile || exit 1

#	create packages (output to 'nuget' folder)
	@$(TIMED) Pack -- $(MAKE) -f publish-makefile pack || exit 1

#	testing packages
#	optional PRERELEASE=1 - testing pre-release versions
#	optional APP_RUN=1 - testing via console app run (quick, to ensure deps were loaded correctly)
	@$(TIMED) Tests -- $(MAKE) -f test-makefile test || exit 1

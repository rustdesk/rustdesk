use super::*;

#[test]
fn a4_edge_marks_fit_inside_the_printable_area() {
    let page = XPS_SIZE {
        width: 793.76,
        height: 1122.56,
    };
    let area = area_from_caps(page, [2480, 150, 2180, 300], [3508, 150, 3207, 300]).unwrap();
    let fit = fit_matrix(page, area).unwrap();
    let pixel = XPS_UNITS_PER_INCH / 300.0;
    assert_eq!(fit.m11, fit.m22);
    assert!(fit.m31 >= 150.0 * pixel && fit.m32 >= 150.0 * pixel);
    assert!(fit.m31 + page.width * fit.m11 <= 2330.0 * pixel);
    assert!(fit.m32 + page.height * fit.m22 <= 3357.0 * pixel);
}

#[test]
fn rounded_a4_matches_a4_but_not_letter() {
    // A 595 x 842 point page and a driver reporting 8.27 x 11.69 inches at 600 dpi.
    let page = XPS_SIZE {
        width: 595.0 * XPS_UNITS_PER_INCH / POINTS_PER_INCH,
        height: 842.0 * XPS_UNITS_PER_INCH / POINTS_PER_INCH,
    };
    assert!(area_from_caps(page, [4962, 70, 4822, 600], [7014, 70, 6644, 600]).is_ok());
    assert!(area_from_caps(page, [5100, 70, 4960, 600], [6600, 70, 6230, 600]).is_err());
}

#[test]
fn landscape_centers_between_unequal_hardware_margins() {
    let page = XPS_SIZE {
        width: 1122.56,
        height: 793.76,
    };
    let area = area_from_caps(page, [7016, 70, 6646, 600], [4961, 70, 4821, 600]).unwrap();
    let fit = fit_matrix(page, area).unwrap();
    let pixel = XPS_UNITS_PER_INCH / 600.0;
    let right = page.width - fit.m31 - fit.m11 * page.width;
    let bottom = page.height - fit.m32 - fit.m22 * page.height;
    assert!((fit.m31 - 70.0 * pixel).abs() < pixel);
    assert!((right - 300.0 * pixel).abs() < pixel);
    assert!((fit.m32 - bottom).abs() < pixel);
}

#[test]
fn borderless_output_keeps_the_original_page() {
    let page = XPS_SIZE {
        width: 793.76,
        height: 1122.56,
    };
    let printable = area_from_caps(page, [2480, 0, 2480, 300], [3508, 0, 3508, 300]).unwrap();
    assert!(fit_matrix(page, printable).is_none());
}

#[test]
fn custom_scale_centers_the_page_at_the_requested_percentage() {
    let size = XPS_SIZE {
        width: 800.0,
        height: 1100.0,
    };
    let matrix = custom_matrix(size, parse_percent("90").unwrap());
    assert_eq!(matrix.m11, 0.9);
    assert_eq!(matrix.m22, 0.9);
    assert_eq!(matrix.m31, 40.0);
    assert_eq!(matrix.m32, 55.0);
}

#[test]
fn actual_size_passes_the_original_job_through() {
    for scale in ["", "actual", "100"] {
        let job = vec![1, 2, 3];
        assert_eq!(prepare("", job.clone(), scale).unwrap(), job);
        assert!(!should_scale_print(scale), "{scale}");
    }
}

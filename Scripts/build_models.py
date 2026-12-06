"""Export and verify a full-precision single-photo Depth Pro 2 S Core ML package."""

import json
from pathlib import Path
from statistics import median
from time import perf_counter

import av
import coremltools as ct
import numpy as np
from PIL import Image, ImageOps

from demo.export.__main__ import (
    CausalStep,
    annotate,
    exported_program,
    load_model,
    merge_functions,
    panning_frames,
    save,
)


ROOT = Path(__file__).resolve().parents[1]
WORK = ROOT / ".work" / "models"
UPSTREAM = ROOT / ".work" / "upstream"
PRESET = "depthpro2-s"
# (width, height). The app runs 1536 x 1152, about the resolution it renders the blur at, and
# keeps 512 x 384 as a fallback. Depth Pro 2 sharpens with input size; on an M-series Mac the
# larger size takes about 150 ms.
SIZES = ((1536, 1152), (1152, 1536), (512, 384), (384, 512))
COMPUTE_UNITS = ct.ComputeUnit.CPU_AND_GPU


def export_full_precision(height: int, width: int, destination: Path) -> Path:
    """Export directly from the float32 checkpoint without the exporter's FP16 fit."""
    model = load_model(PRESET)
    frame = panning_frames(1, height, width)
    step = CausalStep(model, 1, height, width)
    package = ct.convert(
        exported_program(step, frame),
        inputs=[ct.TensorType(name="frame", shape=frame.shape, dtype=np.float32)],
        outputs=[ct.TensorType(name="inverse_depth", dtype=np.float32)],
        minimum_deployment_target=ct.target.iOS18,
        compute_precision=ct.precision.FLOAT32,
        skip_model_load=True,
    )
    package.short_description = f"Depth Pro 2 {PRESET} single-photo, {height}x{width}, FP32."
    package.input_description["frame"] = (
        f"RGB frame (1, 3, {height}, {width}) in [0, 1], scaled and center-cropped"
    )
    package.output_description["inverse_depth"] = (
        f"Inverse depth (1, {height}, {width}) normalized by the focal length"
    )
    annotate(package, {"depthlens.weights": "FP32; no INT8 compression"})
    save(package, destination)
    return destination


def sample_images() -> list[Image.Image]:
    assets = UPSTREAM / "assets"
    with Image.open(assets / "example.jpg") as example:
        photos = [ImageOps.exif_transpose(example).convert("RGB")]
    with av.open(str(assets / "example.mp4")) as video:
        stream = video.streams.video[0]
        wanted = {0, max(1, stream.frames // 2), max(2, stream.frames - 1)}
        for index, frame in enumerate(video.decode(stream)):
            if index in wanted:
                photos.append(frame.to_image().convert("RGB"))
            if index >= max(wanted):
                break
    return photos


def package_size(path: Path) -> float:
    return sum(p.stat().st_size for p in path.rglob("*") if p.is_file()) / 2**20


def predict(path: Path, frames: list[np.ndarray], function: str) -> tuple[list[np.ndarray], float]:
    model = ct.models.MLModel(str(path), function_name=function, compute_units=COMPUTE_UNITS)
    for _ in range(3):
        model.predict({"frame": frames[0]})

    times = []
    outputs = []
    for frame in frames:
        for _ in range(5):
            start = perf_counter()
            depth = model.predict({"frame": frame})["inverse_depth"]
            times.append((perf_counter() - start) * 1_000)
        if not np.isfinite(depth).all():
            raise ValueError(f"{path.name} returned non-finite inverse depth")
        outputs.append(depth.astype(np.float32))
    return outputs, median(times)


def main() -> None:
    WORK.mkdir(parents=True, exist_ok=True)
    fp32_paths, names = [], []
    for width, height in SIZES:
        name = f"{PRESET}_{height}x{width}_w1"
        fp32 = WORK / f"{name}_fp32.mlpackage"
        if not fp32.is_dir():
            export_full_precision(height, width, fp32)
        fp32_paths.append(fp32)
        names.append(f"res_{width}x{height}")

    fp32 = WORK / "DepthPro2-FP32.mlpackage"
    merge_functions(fp32_paths, names, fp32, "Depth Pro 2 S single-photo, FP32 weights/operators.")
    size = package_size(fp32)
    print(f"Package size (MiB). FP32 {size:.2f}", flush=True)

    photos = sample_images()
    metrics = {
        "package_mib": {"fp32": size},
        "photos_per_orientation": len(photos),
        "repeats_per_photo": 5,
        "compute_units": COMPUTE_UNITS.name,
        "orientations": {},
    }
    for name, size in zip(names, SIZES, strict=True):
        frames = [
            np.ascontiguousarray(
                (np.asarray(ImageOps.fit(photo, size), dtype=np.float32) / 255)
                .transpose(2, 0, 1)[None]
                .astype(np.float32)
            )
            for photo in photos
        ]
        outputs, fp32_ms = predict(fp32, frames, name)
        result = {
            "fp32_ms": fp32_ms,
            "finite_outputs": len(outputs),
            "output_shape": list(outputs[0].shape),
        }
        metrics["orientations"][name] = result
        print(f"{name}: {json.dumps(result)}", flush=True)

    (WORK / "benchmark.json").write_text(json.dumps(metrics, indent=2) + "\n")


if __name__ == "__main__":
    main()

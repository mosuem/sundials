#!/usr/bin/env python3
"""Differential numerical reference oracle for SUNDIALS conformance tests.

Computes reference ODE and nonlinear system solutions using NumPy and SciPy
(`scipy.integrate.solve_ivp` and `scipy.optimize.root`) for canonical benchmark
systems exercised by `test/conformance/`.

Protocol (line-delimited JSON on stdin/stdout):
  - Reads one JSON request object per line from stdin (supporting persistent
    interactive sessions as well as single-request or batch invocations).
  - Writes one JSON response object per line to stdout and flushes immediately.
  - Also supports `--input <path>` / `-i <path>` for one-shot file requests and
    `-h` / `--help` (which does not require numpy or scipy).

Supported operations (`"op"`):
  - `"ping"`:
      Returns `{"ok": true, "scipy": "<ver>", "numpy": "<ver>"}`.
  - `"solve_ivp"`:
      Solves a named canonical ODE system (`exponential_decay`,
      `harmonic_oscillator`, `lotka_volterra`, `van_der_pol`, `robertson`,
      `lorenz`, `oregonator`, `linear_system`, `heat_1d`, `brusselator_1d`) at
      requested `t_eval` times.
      Returns `{"ok": true, "t": [...], "y": [[...], ...], "method": ..., "nfev": ...}`
      where `y[k]` is the state vector at `t[k]`.
  - `"solve_root"`:
      Solves a named canonical nonlinear algebraic system (`scalar_poly`,
      `circle_parabola`, `rosenbrock`, `powell_singular`, `trig_system`,
      `bratu_1d`) using `scipy.optimize.root`.
      Returns `{"ok": true, "u": [...], "residual_norm": ..., "method": ..., "success": ...}`.
  - Batch envelope `{"batch": [req1, req2, ...]}`:
      Processes each request in order and returns `{"ok": true, "results": [...]}`.

Exit codes:
  0: Success (or clean EOF in interactive stdin mode)
  1: Request/computation error in `--input` mode
  2: CLI argument error or missing/unreadable `--input` file
  3: Missing required scientific dependency (`numpy` or `scipy`)
"""

from __future__ import annotations

import argparse
import json
import math
from pathlib import Path
import sys
from typing import Any, Callable
import warnings

EXIT_OK = 0
EXIT_ERROR = 1
EXIT_USAGE = 2
EXIT_MISSING_DEP = 3

VALID_IVP_METHODS = frozenset({
    "RK23",
    "RK45",
    "DOP853",
    "Radau",
    "BDF",
    "LSODA",
})
VALID_ROOT_METHODS = frozenset({
    "hybr",
    "lm",
    "broyden1",
    "broyden2",
    "anderson",
    "linearmixing",
    "diagbroyden",
    "excitingmixing",
    "krylov",
    "df-sane",
})
ROOT_METHODS_WITH_JAC = frozenset({"hybr", "lm"})

_DEPS: tuple[Any, Any, Any, Any] | None = None


# ---------------------------------------------------------------------------
# Exceptions & Error Contract
# ---------------------------------------------------------------------------


class OracleError(Exception):
    """Structured error serializable as single-line JSON."""

    def __init__(
        self,
        message: str,
        *,
        code: str = "ORACLE_ERROR",
        exit_code: int = EXIT_ERROR,
        op: str | None = None,
        batch_index: int | None = None,
    ) -> None:
        super().__init__(message)
        self.message = message
        self.code = code
        self.exit_code = exit_code
        self.op = op
        self.batch_index = batch_index

    def to_dict(self) -> dict[str, Any]:
        payload: dict[str, Any] = {
            "ok": False,
            "error": self.message,
            "code": self.code,
        }
        if self.op is not None:
            payload["op"] = self.op
        if self.batch_index is not None:
            payload["batch_index"] = self.batch_index
        return payload

    def to_json_line(self) -> str:
        return json.dumps(self.to_dict(), allow_nan=False)


class OracleValidationError(OracleError):
    """Raised when request schema, system name, or argument validation fails."""

    def __init__(
        self,
        message: str,
        *,
        code: str = "VALIDATION_ERROR",
        op: str | None = None,
        batch_index: int | None = None,
    ) -> None:
        super().__init__(
            message,
            code=code,
            exit_code=EXIT_ERROR,
            op=op,
            batch_index=batch_index,
        )


class OracleComputationError(OracleError):
    """Raised on solver failure or non-finite numerical output."""

    def __init__(
        self,
        message: str,
        *,
        code: str = "COMPUTATION_ERROR",
        op: str | None = None,
        batch_index: int | None = None,
    ) -> None:
        super().__init__(
            message,
            code=code,
            exit_code=EXIT_ERROR,
            op=op,
            batch_index=batch_index,
        )


class OracleDependencyError(OracleError):
    """Raised when numpy or scipy is unavailable in the active Python runtime."""

    def __init__(self, message: str) -> None:
        super().__init__(
            message,
            code="MISSING_DEPENDENCY",
            exit_code=EXIT_MISSING_DEP,
        )


def _load_deps() -> tuple[Any, Any, Any, Any]:
    """Lazily import numpy, scipy, scipy.integrate, and scipy.optimize."""
    global _DEPS
    if _DEPS is not None:
        return _DEPS
    try:
        import numpy as np  # type: ignore[import-not-found]
        import scipy  # type: ignore[import-not-found]
        import scipy.integrate as scipy_integrate  # type: ignore[import-not-found]
        import scipy.optimize as scipy_optimize  # type: ignore[import-not-found]
    except ImportError as exc:
        project_root = Path(__file__).resolve().parent.parent.parent
        venv_py = project_root / ".venv" / "bin" / "python3"
        raise OracleDependencyError(
            f"Required scientific package unavailable in interpreter "
            f"'{sys.executable}': {exc}. Install numpy and scipy or invoke "
            f"with ORACLE_PYTHON={venv_py}."
        ) from exc
    _DEPS = (np, scipy, scipy_integrate, scipy_optimize)
    return _DEPS


# ---------------------------------------------------------------------------
# Strict Input Validators & Serialization Helpers
# ---------------------------------------------------------------------------


def _is_finite_real(val: Any) -> bool:
    if isinstance(val, bool) or not isinstance(val, (int, float)):
        return False
    try:
        return math.isfinite(float(val))
    except OverflowError:
        return False


def _clean_float(val: Any) -> float:
    f = float(val)
    if not math.isfinite(f):
        raise OracleComputationError(
            f"Non-finite output value encountered: {f!r}",
            code="NON_FINITE_OUTPUT",
        )
    return 0.0 if f == 0.0 else f


def _clean_float_list(values: Any) -> list[float]:
    return [_clean_float(v) for v in values]


def _require_str(req: dict[str, Any], key: str) -> str:
    if key not in req or not isinstance(req[key], str) or not req[key].strip():
        raise OracleValidationError(f"Field '{key}' must be a non-empty string")
    return req[key]


def _optional_float(
    req: dict[str, Any],
    key: str,
    default: float,
    *,
    positive: bool = False,
) -> float:
    if key not in req or req[key] is None:
        return default
    val = req[key]
    if not _is_finite_real(val):
        raise OracleValidationError(
            f"Field '{key}' must be a finite real number, got {val!r}"
        )
    f = float(val)
    if positive and f <= 0.0:
        raise OracleValidationError(f"Field '{key}' must be > 0, got {f}")
    return f


def _optional_float_list(
    req: dict[str, Any],
    key: str,
) -> list[float] | None:
    if key not in req or req[key] is None:
        return None
    raw = req[key]
    if not isinstance(raw, list) or not raw:
        raise OracleValidationError(
            f"Field '{key}' must be a non-empty list of finite numbers"
        )
    out: list[float] = []
    for idx, item in enumerate(raw):
        if not _is_finite_real(item):
            raise OracleValidationError(
                f"Field '{key}[{idx}]' must be a finite real number, got {item!r}"
            )
        out.append(float(item))
    return out


def _optional_params(req: dict[str, Any]) -> dict[str, Any]:
    raw = req.get("params")
    if raw is None:
        return {}
    if not isinstance(raw, dict):
        raise OracleValidationError(
            f"Field 'params' must be a JSON object, got {type(raw).__name__}"
        )
    return raw


def _param_float(params: dict[str, Any], key: str, default: float) -> float:
    if key not in params or params[key] is None:
        return default
    val = params[key]
    if not _is_finite_real(val):
        raise OracleValidationError(
            f"Parameter '{key}' must be a finite real number, got {val!r}"
        )
    return float(val)


def _param_int(
    params: dict[str, Any],
    key: str,
    default: int,
    *,
    min_value: int = 1,
) -> int:
    if key not in params or params[key] is None:
        return default
    val = params[key]
    if isinstance(val, bool) or not isinstance(val, int) or val < min_value:
        raise OracleValidationError(
            f"Parameter '{key}' must be an integer >= {min_value}, got {val!r}"
        )
    return int(val)


def _reject_nonstandard_json_const(token: str) -> Any:
    raise OracleValidationError(
        f"Non-standard JSON constant not allowed: {token}",
        code="INVALID_JSON",
    )


def parse_json_text(raw_text: str) -> Any:
    """Strictly parse RFC 8259 JSON (rejecting empty input and NaN/Infinity)."""
    if not raw_text.strip():
        raise OracleValidationError("Empty JSON input", code="INVALID_JSON")
    try:
        return json.loads(raw_text, parse_constant=_reject_nonstandard_json_const)
    except OracleError:
        raise
    except (json.JSONDecodeError, ValueError) as exc:
        raise OracleValidationError(
            f"Invalid JSON input: {exc}",
            code="INVALID_JSON",
        ) from exc


def serialize_response(response: dict[str, Any]) -> str:
    """Serialize response strictly as RFC 8259 JSON (forbidding NaN/Inf)."""
    try:
        return json.dumps(response, allow_nan=False)
    except (ValueError, TypeError) as exc:
        raise OracleComputationError(
            f"Failed to serialize response as strict JSON: {exc}",
            code="NON_FINITE_OUTPUT",
        ) from exc


# ---------------------------------------------------------------------------
# Canonical ODE Systems (solve_ivp)
# ---------------------------------------------------------------------------


OdeSpec = tuple[
    Callable[[float, Any], Any],  # rhs(t, y)
    Callable[[float, Any], Any] | None,  # jac(t, y) or None
    Any,  # default y0 (np.ndarray)
    str,  # default SciPy method
]


def _build_ode_system(
    system: str,
    y0_override: list[float] | None,
    params: dict[str, Any],
    np: Any,
) -> OdeSpec:
    if system == "exponential_decay":
        raw_lambdas = params.get("lambdas")
        if raw_lambdas is not None:
            if not isinstance(raw_lambdas, list) or not raw_lambdas:
                raise OracleValidationError(
                    "Parameter 'lambdas' must be a non-empty list of numbers"
                )
            for idx, v in enumerate(raw_lambdas):
                if not _is_finite_real(v):
                    raise OracleValidationError(
                        f"Parameter 'lambdas[{idx}]' must be finite, got {v!r}"
                    )
            lam_vec = np.asarray(raw_lambdas, dtype=np.float64)
            default_y0 = np.ones(len(lam_vec), dtype=np.float64)

            def rhs(_t: float, y: Any) -> Any:
                return -lam_vec * y

            def jac(_t: float, _y: Any) -> Any:
                return np.diag(-lam_vec)

            return rhs, jac, default_y0, "DOP853"

        lam = _param_float(
            params,
            "lambda",
            _param_float(params, "k", 1.0),
        )
        n = len(y0_override) if y0_override is not None else 1
        default_y0 = np.ones(n, dtype=np.float64)

        def rhs_scalar(_t: float, y: Any) -> Any:
            return -lam * y

        def jac_scalar(_t: float, y: Any) -> Any:
            return -lam * np.eye(len(y), dtype=np.float64)

        return rhs_scalar, jac_scalar, default_y0, "DOP853"

    if system == "harmonic_oscillator":
        omega = _param_float(params, "omega", 1.0)
        zeta = _param_float(params, "zeta", 0.0)
        default_y0 = np.array([1.0, 0.0], dtype=np.float64)
        w2 = omega * omega
        c = 2.0 * zeta * omega

        def rhs(_t: float, y: Any) -> Any:
            return np.array([y[1], -w2 * y[0] - c * y[1]], dtype=np.float64)

        def jac(_t: float, _y: Any) -> Any:
            return np.array([[0.0, 1.0], [-w2, -c]], dtype=np.float64)

        return rhs, jac, default_y0, "DOP853"

    if system == "lotka_volterra":
        alpha = _param_float(params, "alpha", 1.5)
        beta = _param_float(params, "beta", 1.0)
        gamma = _param_float(params, "gamma", 3.0)
        delta = _param_float(params, "delta", 1.0)
        default_y0 = np.array([10.0, 5.0], dtype=np.float64)

        def rhs(_t: float, y: Any) -> Any:
            u, v = y[0], y[1]
            return np.array(
                [alpha * u - beta * u * v, delta * u * v - gamma * v],
                dtype=np.float64,
            )

        def jac(_t: float, y: Any) -> Any:
            u, v = y[0], y[1]
            return np.array(
                [[alpha - beta * v, -beta * u], [delta * v, delta * u - gamma]],
                dtype=np.float64,
            )

        return rhs, jac, default_y0, "DOP853"

    if system == "van_der_pol":
        mu = _param_float(params, "mu", 1.0)
        default_y0 = np.array([2.0, 0.0], dtype=np.float64)
        default_method = "Radau" if abs(mu) > 5.0 else "DOP853"

        def rhs(_t: float, y: Any) -> Any:
            y0, y1 = y[0], y[1]
            return np.array(
                [y1, mu * (1.0 - y0 * y0) * y1 - y0],
                dtype=np.float64,
            )

        def jac(_t: float, y: Any) -> Any:
            y0, y1 = y[0], y[1]
            return np.array(
                [[0.0, 1.0], [-2.0 * mu * y0 * y1 - 1.0, mu * (1.0 - y0 * y0)]],
                dtype=np.float64,
            )

        return rhs, jac, default_y0, default_method

    if system == "robertson":
        k1 = _param_float(params, "k1", 0.04)
        k2 = _param_float(params, "k2", 1.0e4)
        k3 = _param_float(params, "k3", 3.0e7)
        default_y0 = np.array([1.0, 0.0, 0.0], dtype=np.float64)

        def rhs(_t: float, y: Any) -> Any:
            y0, y1, y2 = y[0], y[1], y[2]
            return np.array(
                [
                    -k1 * y0 + k2 * y1 * y2,
                    k1 * y0 - k2 * y1 * y2 - k3 * y1 * y1,
                    k3 * y1 * y1,
                ],
                dtype=np.float64,
            )

        def jac(_t: float, y: Any) -> Any:
            y1, y2 = y[1], y[2]
            return np.array(
                [
                    [-k1, k2 * y2, k2 * y1],
                    [k1, -k2 * y2 - 2.0 * k3 * y1, -k2 * y1],
                    [0.0, 2.0 * k3 * y1, 0.0],
                ],
                dtype=np.float64,
            )

        return rhs, jac, default_y0, "Radau"

    if system == "lorenz":
        sigma = _param_float(params, "sigma", 10.0)
        rho = _param_float(params, "rho", 28.0)
        beta = _param_float(params, "beta", 8.0 / 3.0)
        default_y0 = np.array([1.0, 1.0, 1.0], dtype=np.float64)

        def rhs(_t: float, y: Any) -> Any:
            x, y1, z = y[0], y[1], y[2]
            return np.array(
                [sigma * (y1 - x), x * (rho - z) - y1, x * y1 - beta * z],
                dtype=np.float64,
            )

        def jac(_t: float, y: Any) -> Any:
            x, y1, z = y[0], y[1], y[2]
            return np.array(
                [[-sigma, sigma, 0.0], [rho - z, -1.0, -x], [y1, x, -beta]],
                dtype=np.float64,
            )

        return rhs, jac, default_y0, "DOP853"

    if system == "oregonator":
        s = _param_float(params, "s", 77.27)
        w = _param_float(params, "w", 0.161)
        q = _param_float(params, "q", 8.375e-6)
        default_y0 = np.array([1.0, 2.0, 3.0], dtype=np.float64)

        def rhs(_t: float, y: Any) -> Any:
            y0, y1, y2 = y[0], y[1], y[2]
            return np.array(
                [
                    s * (y1 - y0 * y1 + y0 - q * y0 * y0),
                    (-y1 - y0 * y1 + y2) / s,
                    w * (y0 - y2),
                ],
                dtype=np.float64,
            )

        def jac(_t: float, y: Any) -> Any:
            y0, y1 = y[0], y[1]
            return np.array(
                [
                    [s * (-y1 + 1.0 - 2.0 * q * y0), s * (1.0 - y0), 0.0],
                    [-y1 / s, (-1.0 - y0) / s, 1.0 / s],
                    [w, 0.0, -w],
                ],
                dtype=np.float64,
            )

        return rhs, jac, default_y0, "Radau"

    if system == "linear_system":
        raw_a = params.get("A")
        if raw_a is None:
            mat_a = np.array([[-1.0, 0.5], [-0.5, -2.0]], dtype=np.float64)
        else:
            mat_a = _parse_square_matrix(raw_a, "A", np)
        n = mat_a.shape[0]
        raw_b = params.get("b")
        if raw_b is None:
            vec_b = np.zeros(n, dtype=np.float64)
        else:
            if not isinstance(raw_b, list) or len(raw_b) != n:
                raise OracleValidationError(
                    f"Parameter 'b' must be a list of length {n}"
                )
            for idx, v in enumerate(raw_b):
                if not _is_finite_real(v):
                    raise OracleValidationError(
                        f"Parameter 'b[{idx}]' must be finite, got {v!r}"
                    )
            vec_b = np.asarray(raw_b, dtype=np.float64)
        default_y0 = np.zeros(n, dtype=np.float64)
        default_y0[0] = 1.0

        eigvals = np.linalg.eigvals(mat_a)
        max_eig = float(np.max(np.abs(eigvals))) if n > 0 else 0.0
        default_method = "Radau" if max_eig > 50.0 else "DOP853"

        def rhs(_t: float, y: Any) -> Any:
            return mat_a @ y + vec_b

        def jac(_t: float, _y: Any) -> Any:
            return mat_a

        return rhs, jac, default_y0, default_method

    if system == "heat_1d":
        alpha = _param_float(params, "alpha", 1.0)
        length = _param_float(params, "L", 1.0)
        if length <= 0.0:
            raise OracleValidationError(f"Parameter 'L' must be > 0, got {length}")
        bc_left = _param_float(params, "bc_left", 0.0)
        bc_right = _param_float(params, "bc_right", 0.0)
        n = (
            len(y0_override)
            if y0_override is not None
            else _param_int(params, "n", 10, min_value=1)
        )
        h = length / (n + 1)
        inv_h2 = alpha / (h * h)
        x_grid = np.linspace(h, length - h, n)
        default_y0 = np.sin(math.pi * x_grid / length)

        mat_j = np.zeros((n, n), dtype=np.float64)
        for i in range(n):
            mat_j[i, i] = -2.0 * inv_h2
            if i > 0:
                mat_j[i, i - 1] = inv_h2
            if i + 1 < n:
                mat_j[i, i + 1] = inv_h2

        bc_vec = np.zeros(n, dtype=np.float64)
        bc_vec[0] += inv_h2 * bc_left
        bc_vec[-1] += inv_h2 * bc_right

        def rhs(_t: float, y: Any) -> Any:
            return mat_j @ y + bc_vec

        def jac(_t: float, _y: Any) -> Any:
            return mat_j

        return rhs, jac, default_y0, "Radau"

    if system == "brusselator_1d":
        a_param = _param_float(params, "A", 1.0)
        b_param = _param_float(params, "B", 3.0)
        du = _param_float(params, "Du", 0.02)
        dv = _param_float(params, "Dv", 0.02)
        length = _param_float(params, "L", 1.0)
        if length <= 0.0:
            raise OracleValidationError(f"Parameter 'L' must be > 0, got {length}")
        layout = params.get("layout", "interleaved")
        if layout not in ("interleaved", "split"):
            raise OracleValidationError(
                f"Parameter 'layout' must be 'interleaved' or 'split', got {layout!r}"
            )
        bc = params.get("bc", "dirichlet")
        if bc not in ("dirichlet", "periodic"):
            raise OracleValidationError(
                f"Parameter 'bc' must be 'dirichlet' or 'periodic', got {bc!r}"
            )

        if y0_override is not None:
            if len(y0_override) % 2 != 0 or len(y0_override) < 2:
                raise OracleValidationError(
                    "brusselator_1d requires an even state length >= 2"
                )
            n_grid = len(y0_override) // 2
        else:
            n_grid = _param_int(params, "n", 10, min_value=2)

        h = length / (n_grid if bc == "periodic" else n_grid + 1)
        cu = du / (h * h)
        cv = dv / (h * h)
        u_bc = a_param
        v_bc = b_param / a_param if a_param != 0.0 else 0.0

        x_grid = (
            np.linspace(0.0, length, n_grid, endpoint=False)
            if bc == "periodic"
            else np.linspace(h, length - h, n_grid)
        )
        u0 = a_param + 0.1 * np.sin(math.pi * x_grid / length)
        v0 = np.full(n_grid, v_bc, dtype=np.float64)
        if layout == "interleaved":
            default_y0 = np.empty(2 * n_grid, dtype=np.float64)
            default_y0[0::2] = u0
            default_y0[1::2] = v0
        else:
            default_y0 = np.concatenate([u0, v0])

        def _unpack(y: Any) -> tuple[Any, Any]:
            if layout == "interleaved":
                return y[0::2], y[1::2]
            return y[:n_grid], y[n_grid:]

        def _pack(u_arr: Any, v_arr: Any) -> Any:
            if layout == "interleaved":
                out = np.empty(2 * n_grid, dtype=np.float64)
                out[0::2] = u_arr
                out[1::2] = v_arr
                return out
            return np.concatenate([u_arr, v_arr])

        def _laplacian(arr: Any, bc_val: float) -> Any:
            if bc == "periodic":
                return np.roll(arr, 1) - 2.0 * arr + np.roll(arr, -1)
            out = -2.0 * arr
            if n_grid > 1:
                out[1:] += arr[:-1]
                out[:-1] += arr[1:]
            out[0] += bc_val
            out[-1] += bc_val
            return out

        def rhs(_t: float, y: Any) -> Any:
            u, v = _unpack(y)
            u2v = u * u * v
            du_dt = a_param + u2v - (b_param + 1.0) * u + cu * _laplacian(u, u_bc)
            dv_dt = b_param * u - u2v + cv * _laplacian(v, v_bc)
            return _pack(du_dt, dv_dt)

        def jac(_t: float, y: Any) -> Any:
            u, v = _unpack(y)
            dim = 2 * n_grid
            mat = np.zeros((dim, dim), dtype=np.float64)
            for i in range(n_grid):
                iu = 2 * i if layout == "interleaved" else i
                iv = 2 * i + 1 if layout == "interleaved" else n_grid + i
                mat[iu, iu] = 2.0 * u[i] * v[i] - (b_param + 1.0) - 2.0 * cu
                mat[iu, iv] = u[i] * u[i]
                mat[iv, iu] = b_param - 2.0 * u[i] * v[i]
                mat[iv, iv] = -u[i] * u[i] - 2.0 * cv

                neighbors: list[int] = []
                if bc == "periodic":
                    neighbors.append((i - 1) % n_grid)
                    neighbors.append((i + 1) % n_grid)
                else:
                    if i > 0:
                        neighbors.append(i - 1)
                    if i + 1 < n_grid:
                        neighbors.append(i + 1)
                for nb in neighbors:
                    nb_u = 2 * nb if layout == "interleaved" else nb
                    nb_v = 2 * nb + 1 if layout == "interleaved" else n_grid + nb
                    mat[iu, nb_u] += cu
                    mat[iv, nb_v] += cv
            return mat

        return rhs, jac, default_y0, "Radau"

    raise OracleValidationError(
        f"Unknown ODE system {system!r}. Expected one of: "
        "exponential_decay, harmonic_oscillator, lotka_volterra, van_der_pol, "
        "robertson, lorenz, oregonator, linear_system, heat_1d, brusselator_1d"
    )


def _parse_square_matrix(raw: Any, name: str, np: Any) -> Any:
    if not isinstance(raw, list) or not raw:
        raise OracleValidationError(f"Parameter '{name}' must be a non-empty matrix")
    if isinstance(raw[0], list):
        n = len(raw)
        rows: list[list[float]] = []
        for i, row in enumerate(raw):
            if not isinstance(row, list) or len(row) != n:
                raise OracleValidationError(
                    f"Parameter '{name}[{i}]' must be a list of length {n}"
                )
            parsed_row: list[float] = []
            for j, val in enumerate(row):
                if not _is_finite_real(val):
                    raise OracleValidationError(
                        f"Parameter '{name}[{i}][{j}]' must be finite, got {val!r}"
                    )
                parsed_row.append(float(val))
            rows.append(parsed_row)
        return np.asarray(rows, dtype=np.float64)

    side = int(round(math.sqrt(len(raw))))
    if side * side != len(raw):
        raise OracleValidationError(
            f"Flat matrix '{name}' length {len(raw)} is not a perfect square"
        )
    flat: list[float] = []
    for idx, val in enumerate(raw):
        if not _is_finite_real(val):
            raise OracleValidationError(
                f"Parameter '{name}[{idx}]' must be finite, got {val!r}"
            )
        flat.append(float(val))
    return np.asarray(flat, dtype=np.float64).reshape((side, side))


# ---------------------------------------------------------------------------
# Canonical Nonlinear Root Systems (solve_root)
# ---------------------------------------------------------------------------


RootSpec = tuple[
    Callable[[Any], Any],  # fun(u)
    Callable[[Any], Any] | None,  # jac(u) or None
    Any,  # default u0 (np.ndarray)
]


def _build_root_system(
    system: str,
    u0_override: list[float] | None,
    params: dict[str, Any],
    np: Any,
) -> RootSpec:
    if system == "scalar_poly":
        if "coeffs" in params and params["coeffs"] is not None:
            raw_c = params["coeffs"]
            if not isinstance(raw_c, list) or len(raw_c) < 2:
                raise OracleValidationError(
                    "Parameter 'coeffs' must be a list of at least 2 numbers "
                    "(ascending powers: c0 + c1*u + c2*u^2 + ...)"
                )
            coeffs = [float(v) for v in raw_c if _is_finite_real(v)]
            if len(coeffs) != len(raw_c):
                raise OracleValidationError(
                    "All entries of 'coeffs' must be finite real numbers"
                )
        elif "c" in params and params["c"] is not None:
            c_val = _param_float(params, "c", 4.0)
            coeffs = [-c_val, 0.0, 1.0]  # u^2 - c = 0
        else:
            # Classic Newton polynomial: u^3 - 2u - 5 = 0 (root ~2.0945514815423265)
            coeffs = [-5.0, -2.0, 0.0, 1.0]

        default_u0 = np.array([2.0], dtype=np.float64)

        def fun(u: Any) -> Any:
            x = float(u[0])
            val = 0.0
            for k in range(len(coeffs) - 1, -1, -1):
                val = val * x + coeffs[k]
            return np.array([val], dtype=np.float64)

        def jac(u: Any) -> Any:
            x = float(u[0])
            dval = 0.0
            for k in range(len(coeffs) - 1, 0, -1):
                dval = dval * x + k * coeffs[k]
            return np.array([[dval]], dtype=np.float64)

        return fun, jac, default_u0

    if system == "circle_parabola":
        r = _param_float(params, "r", 2.0)
        a = _param_float(params, "a", 1.0)
        b = _param_float(params, "b", 0.0)
        r2 = r * r
        default_u0 = np.array([1.0, 1.0], dtype=np.float64)

        def fun(u: Any) -> Any:
            x, y = u[0], u[1]
            return np.array([x * x + y * y - r2, y - a * x * x - b], dtype=np.float64)

        def jac(u: Any) -> Any:
            x, y = u[0], u[1]
            return np.array([[2.0 * x, 2.0 * y], [-2.0 * a * x, 1.0]], dtype=np.float64)

        return fun, jac, default_u0

    if system == "rosenbrock":
        a = _param_float(params, "a", 1.0)
        b = _param_float(params, "b", 10.0)
        if u0_override is not None:
            if len(u0_override) % 2 != 0 or len(u0_override) < 2:
                raise OracleValidationError(
                    "rosenbrock requires an even state length >= 2"
                )
            n = len(u0_override)
        else:
            n = _param_int(params, "n", 2, min_value=2)
            if n % 2 != 0:
                raise OracleValidationError("rosenbrock parameter 'n' must be even")
        default_u0 = np.tile(np.array([-1.2, 1.0], dtype=np.float64), n // 2)

        def fun(u: Any) -> Any:
            out = np.empty(n, dtype=np.float64)
            for i in range(0, n, 2):
                out[i] = a - u[i]
                out[i + 1] = b * (u[i + 1] - u[i] * u[i])
            return out

        def jac(u: Any) -> Any:
            mat = np.zeros((n, n), dtype=np.float64)
            for i in range(0, n, 2):
                mat[i, i] = -1.0
                mat[i + 1, i] = -2.0 * b * u[i]
                mat[i + 1, i + 1] = b
            return mat

        return fun, jac, default_u0

    if system == "powell_singular":
        s5 = math.sqrt(5.0)
        s10 = math.sqrt(10.0)
        default_u0 = np.array([3.0, -1.0, 0.0, 1.0], dtype=np.float64)

        def fun(u: Any) -> Any:
            u0, u1, u2, u3 = u[0], u[1], u[2], u[3]
            return np.array(
                [
                    u0 + 10.0 * u1,
                    s5 * (u2 - u3),
                    (u1 - 2.0 * u2) ** 2,
                    s10 * ((u0 - u3) ** 2),
                ],
                dtype=np.float64,
            )

        def jac(u: Any) -> Any:
            u0, u1, u2, u3 = u[0], u[1], u[2], u[3]
            d2 = u1 - 2.0 * u2
            d3 = u0 - u3
            return np.array(
                [
                    [1.0, 10.0, 0.0, 0.0],
                    [0.0, 0.0, s5, -s5],
                    [0.0, 2.0 * d2, -4.0 * d2, 0.0],
                    [2.0 * s10 * d3, 0.0, 0.0, -2.0 * s10 * d3],
                ],
                dtype=np.float64,
            )

        return fun, jac, default_u0

    if system == "trig_system":
        n = (
            len(u0_override)
            if u0_override is not None
            else _param_int(params, "n", 5, min_value=1)
        )
        default_u0 = np.full(n, 1.0 / n, dtype=np.float64)
        idx_1based = np.arange(1, n + 1, dtype=np.float64)

        def fun(u: Any) -> Any:
            cos_u = np.cos(u)
            sin_u = np.sin(u)
            sum_cos = float(np.sum(cos_u))
            return n - sum_cos + idx_1based * (1.0 - cos_u) - sin_u

        def jac(u: Any) -> Any:
            sin_u = np.sin(u)
            cos_u = np.cos(u)
            mat = np.tile(sin_u, (n, 1))
            for i in range(n):
                mat[i, i] += idx_1based[i] * sin_u[i] - cos_u[i]
            return mat

        return fun, jac, default_u0

    if system == "bratu_1d":
        lam = _param_float(params, "lambda", 1.0)
        n = (
            len(u0_override)
            if u0_override is not None
            else _param_int(params, "n", 10, min_value=1)
        )
        h = 1.0 / (n + 1)
        inv_h2 = 1.0 / (h * h)
        default_u0 = np.zeros(n, dtype=np.float64)

        def fun(u: Any) -> Any:
            lap = -2.0 * u
            if n > 1:
                lap[1:] += u[:-1]
                lap[:-1] += u[1:]
            return inv_h2 * lap + lam * np.exp(u)

        def jac(u: Any) -> Any:
            mat = np.zeros((n, n), dtype=np.float64)
            exp_u = np.exp(u)
            for i in range(n):
                mat[i, i] = -2.0 * inv_h2 + lam * exp_u[i]
                if i > 0:
                    mat[i, i - 1] = inv_h2
                if i + 1 < n:
                    mat[i, i + 1] = inv_h2
            return mat

        return fun, jac, default_u0

    raise OracleValidationError(
        f"Unknown nonlinear system {system!r}. Expected one of: "
        "scalar_poly, circle_parabola, rosenbrock, powell_singular, "
        "trig_system, bratu_1d"
    )


# ---------------------------------------------------------------------------
# Operation Handlers
# ---------------------------------------------------------------------------


def _op_ping(_req: dict[str, Any]) -> dict[str, Any]:
    np, scipy, _, _ = _load_deps()
    return {
        "ok": True,
        "scipy": str(scipy.__version__),
        "numpy": str(np.__version__),
    }


def _op_solve_ivp(req: dict[str, Any]) -> dict[str, Any]:
    np, _, scipy_integrate, _ = _load_deps()

    system = _require_str(req, "system")
    params = _optional_params(req)
    y0_override = _optional_float_list(req, "y0")
    rhs, jac, default_y0, default_method = _build_ode_system(
        system, y0_override, params, np
    )

    if y0_override is not None:
        if len(y0_override) != len(default_y0):
            raise OracleValidationError(
                f"System '{system}' expects y0 of length {len(default_y0)}, "
                f"got {len(y0_override)}"
            )
        y0 = np.asarray(y0_override, dtype=np.float64)
    else:
        y0 = default_y0

    t_eval_list = _optional_float_list(req, "t_eval")
    t_span_list = _optional_float_list(req, "t_span")
    if t_span_list is not None:
        if len(t_span_list) != 2:
            raise OracleValidationError("Field 't_span' must have length 2")
        t0, t1 = t_span_list[0], t_span_list[1]
        if t_eval_list is None:
            t_eval_list = [t1]
    elif t_eval_list is not None:
        t0 = _optional_float(req, "t0", 0.0)
        t1 = t_eval_list[-1]
    else:
        raise OracleValidationError(
            "Either 't_eval' or 't_span' must be provided for solve_ivp"
        )

    method = req.get("method")
    if method is None:
        method = default_method
    elif not isinstance(method, str) or method not in VALID_IVP_METHODS:
        raise OracleValidationError(
            f"Field 'method' must be one of {sorted(VALID_IVP_METHODS)}, "
            f"got {method!r}"
        )

    rtol = _optional_float(req, "rtol", 1e-11, positive=True)
    raw_atol = req.get("atol", 1e-13)
    if isinstance(raw_atol, list):
        atol_list = _optional_float_list(req, "atol")
        assert atol_list is not None
        if len(atol_list) != len(y0) or any(v <= 0.0 for v in atol_list):
            raise OracleValidationError(
                f"Vector 'atol' must have {len(y0)} positive values"
            )
        atol: Any = np.asarray(atol_list, dtype=np.float64)
    else:
        atol = _optional_float(req, "atol", 1e-13, positive=True)

    kwargs: dict[str, Any] = {
        "method": method,
        "t_eval": t_eval_list,
        "rtol": rtol,
        "atol": atol,
    }
    if jac is not None and method in ("Radau", "BDF"):
        kwargs["jac"] = jac
    if "max_step" in req and req["max_step"] is not None:
        kwargs["max_step"] = _optional_float(req, "max_step", math.inf, positive=True)

    with warnings.catch_warnings():
        warnings.simplefilter("ignore")
        sol = scipy_integrate.solve_ivp(rhs, (t0, t1), y0, **kwargs)

    if not sol.success:
        raise OracleComputationError(
            f"solve_ivp failed for '{system}' ({method}): {sol.message}",
            code="SOLVER_FAILED",
            op="solve_ivp",
        )

    t_out = _clean_float_list(sol.t)
    y_rows = [_clean_float_list(row) for row in sol.y.T]
    return {
        "ok": True,
        "t": t_out,
        "y": y_rows,
        "method": method,
        "nfev": int(sol.nfev),
    }


def _op_solve_root(req: dict[str, Any]) -> dict[str, Any]:
    np, _, _, scipy_optimize = _load_deps()

    system = _require_str(req, "system")
    params = _optional_params(req)
    u0_override = _optional_float_list(req, "u0")
    fun, jac, default_u0 = _build_root_system(system, u0_override, params, np)

    if u0_override is not None:
        if len(u0_override) != len(default_u0):
            raise OracleValidationError(
                f"System '{system}' expects u0 of length {len(default_u0)}, "
                f"got {len(u0_override)}"
            )
        u0 = np.asarray(u0_override, dtype=np.float64)
    else:
        u0 = default_u0

    method = req.get("method")
    if method is None:
        method = "hybr"
    elif not isinstance(method, str) or method not in VALID_ROOT_METHODS:
        raise OracleValidationError(
            f"Field 'method' must be one of {sorted(VALID_ROOT_METHODS)}, "
            f"got {method!r}"
        )

    tol = _optional_float(req, "tol", 1e-12, positive=True)
    use_jac = jac if method in ROOT_METHODS_WITH_JAC else None

    with warnings.catch_warnings():
        warnings.simplefilter("ignore")
        sol = scipy_optimize.root(fun, u0, jac=use_jac, method=method, tol=tol)

    u_out = _clean_float_list(sol.x)
    residual = np.asarray(fun(sol.x), dtype=np.float64)
    residual_norm = _clean_float(np.linalg.norm(residual))

    if not sol.success and residual_norm > max(1e-6, tol * 1e4):
        raise OracleComputationError(
            f"scipy.optimize.root failed for '{system}' ({method}): "
            f"{sol.message} (residual_norm={residual_norm})",
            code="SOLVER_FAILED",
            op="solve_root",
        )

    return {
        "ok": True,
        "u": u_out,
        "residual_norm": residual_norm,
        "method": method,
        "success": bool(sol.success),
    }


_OPERATIONS: dict[str, Callable[[dict[str, Any]], dict[str, Any]]] = {
    "ping": _op_ping,
    "solve_ivp": _op_solve_ivp,
    "solve_root": _op_solve_root,
}


def dispatch_request(req: Any) -> dict[str, Any]:
    if not isinstance(req, dict):
        raise OracleValidationError(
            f"Request must be a JSON object, got {type(req).__name__}",
            code="INVALID_PAYLOAD",
        )
    op = req.get("op")
    if not isinstance(op, str) or op not in _OPERATIONS:
        raise OracleValidationError(
            f"Unsupported operation {op!r}; expected one of {sorted(_OPERATIONS)}",
            code="UNKNOWN_OP",
        )
    try:
        return _OPERATIONS[op](req)
    except OracleError as err:
        if err.op is None:
            err.op = op
        raise
    except ValueError as exc:
        raise OracleValidationError(
            f"Invalid input for '{op}': {exc}",
            code="VALIDATION_ERROR",
            op=op,
        ) from exc


def process_payload(payload: Any) -> dict[str, Any]:
    if not isinstance(payload, dict):
        raise OracleValidationError(
            f"Top-level JSON payload must be an object, got {type(payload).__name__}",
            code="INVALID_PAYLOAD",
        )
    if "batch" in payload:
        items = payload["batch"]
        if not isinstance(items, list):
            raise OracleValidationError(
                f"Field 'batch' must be a list, got {type(items).__name__}",
                code="INVALID_PAYLOAD",
            )
        results: list[dict[str, Any]] = []
        for idx, item in enumerate(items):
            try:
                results.append(dispatch_request(item))
            except OracleError as err:
                err.batch_index = idx
                if (
                    err.op is None
                    and isinstance(item, dict)
                    and isinstance(item.get("op"), str)
                ):
                    err.op = item["op"]
                raise
        return {"ok": True, "results": results}
    return dispatch_request(payload)


# ---------------------------------------------------------------------------
# CLI Entrypoint (Line-Delimited Interactive Session + One-Shot --input)
# ---------------------------------------------------------------------------


class _OracleArgumentParser(argparse.ArgumentParser):
    def error(self, message: str) -> None:  # type: ignore[override]
        raise OracleError(message, code="CLI_ERROR", exit_code=EXIT_USAGE)


def build_arg_parser() -> argparse.ArgumentParser:
    parser = _OracleArgumentParser(
        prog="oracle.py",
        description=(
            "Differential SciPy/NumPy numerical reference oracle for SUNDIALS "
            "conformance tests. Reads line-delimited JSON requests on stdin "
            "and writes one JSON response per line to stdout."
        ),
    )
    parser.add_argument(
        "-i",
        "--input",
        metavar="PATH",
        help="Read a single JSON request or batch envelope from PATH instead of stdin.",
    )
    return parser


def _run_input_file(path_str: str) -> int:
    input_path = Path(path_str)
    try:
        raw_text = input_path.read_text(encoding="utf-8")
    except (OSError, UnicodeDecodeError) as exc:
        raise OracleError(
            f"Cannot read input file '{path_str}': {exc}",
            code="INPUT_FILE_ERROR",
            exit_code=EXIT_USAGE,
        ) from exc

    payload = parse_json_text(raw_text)
    _load_deps()
    response = process_payload(payload)
    sys.stdout.write(serialize_response(response) + "\n")
    sys.stdout.flush()
    return EXIT_OK


def _run_stdin_session() -> int:
    for raw_line in sys.stdin:
        line = raw_line.strip()
        if not line:
            continue
        try:
            payload = parse_json_text(line)
            response = process_payload(payload)
            encoded = serialize_response(response)
            sys.stdout.write(encoded + "\n")
            sys.stdout.flush()
        except OracleDependencyError as dep_err:
            sys.stdout.write(dep_err.to_json_line() + "\n")
            sys.stdout.flush()
            return dep_err.exit_code
        except OracleError as err:
            sys.stdout.write(err.to_json_line() + "\n")
            sys.stdout.flush()
        except Exception as exc:  # pragma: no cover - defensive catch-all
            err = OracleError(
                f"Unexpected internal oracle error: {type(exc).__name__}: {exc}",
                code="INTERNAL_ERROR",
                exit_code=EXIT_ERROR,
            )
            sys.stdout.write(err.to_json_line() + "\n")
            sys.stdout.flush()
    return EXIT_OK


def main(argv: list[str] | None = None) -> int:
    try:
        parser = build_arg_parser()
        args = parser.parse_args(argv)
        if args.input is not None:
            return _run_input_file(args.input)
        return _run_stdin_session()
    except OracleError as err:
        sys.stderr.write(err.to_json_line() + "\n")
        sys.stderr.flush()
        return err.exit_code
    except Exception as exc:  # pragma: no cover - defensive catch-all
        err = OracleError(
            f"Unexpected internal oracle error: {type(exc).__name__}: {exc}",
            code="INTERNAL_ERROR",
            exit_code=EXIT_ERROR,
        )
        sys.stderr.write(err.to_json_line() + "\n")
        sys.stderr.flush()
        return EXIT_ERROR


if __name__ == "__main__":
    raise SystemExit(main())

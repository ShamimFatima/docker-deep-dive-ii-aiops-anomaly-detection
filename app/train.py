import argparse
import datetime
import hashlib
from pathlib import Path
import joblib
import numpy as np
import sklearn
from sklearn.ensemble import IsolationForest

p = argparse.ArgumentParser()
p.add_argument("--out", required=True)
p.add_argument("--samples", type=int, default=5000)
p.add_argument("--token-file", default="/run/secrets/model_token")
a = p.parse_args()

rng = np.random.default_rng(42)
X = np.column_stack([
    rng.normal(5, 10, a.samples).clip(0, None),
    rng.normal(30, 8, a.samples).clip(0, 100),
    rng.normal(10, 6, a.samples).clip(1, None)
])
model = IsolationForest(
    n_estimators=100, contamination=0.01, random_state=42
).fit(X)

tf = Path(a.token_file)
token_fp = hashlib.sha256(tf.read_bytes().strip()).hexdigest()[:12] if tf.is_file() else "none"

meta = {
    "algorithm": "IsolationForest",
    "sklearn": sklearn.__version__,
    "samples": a.samples,
    "trained_at": datetime.datetime.now(datetime.timezone.utc).isoformat(timespec="seconds"),
    "signed_by": token_fp
}
out = Path(a.out)
out.parent.mkdir(parents=True, exist_ok=True)
joblib.dump({"model": model, "meta": meta}, out)
print(f"model written to {out} meta={meta}")

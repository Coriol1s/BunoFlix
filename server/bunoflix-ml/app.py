"""BunoFlix ML service.

Reads each Jellyfin user's taste log (saved by the app as a display-preferences
entry), trains a small logistic-regression model overnight at low priority, and
scores candidate titles for the app. If this service is down the app falls back
to its on-device model, so nothing depends on it.
"""
import json
import os
import threading
import time
import urllib.parse
import urllib.request

import joblib
from fastapi import FastAPI, Header, HTTPException
from pydantic import BaseModel
from sklearn.feature_extraction import DictVectorizer
from sklearn.linear_model import LogisticRegression

TOKEN = os.environ.get("TOKEN", "")
JF_URL = os.environ.get("JELLYFIN_URL", "").rstrip("/")
JF_KEY = os.environ.get("JELLYFIN_KEY", "")
DATA = os.environ.get("DATA_DIR", "/data")
RETRAIN_HOURS = float(os.environ.get("RETRAIN_HOURS", "24"))
os.makedirs(os.path.join(DATA, "models"), exist_ok=True)
try:
    os.nice(10)  # training must never get in the way of Jellyfin
except OSError:
    pass

app = FastAPI(title="BunoFlix ML")
_models = {}
_status = {"last_train": None, "users": {}}


def _auth(authorization):
    if TOKEN and authorization != f"Bearer {TOKEN}":
        raise HTTPException(status_code=401, detail="bad token")


def _jf(path):
    req = urllib.request.Request(
        JF_URL + path,
        headers={
            "Authorization": f'MediaBrowser Token="{JF_KEY}"',
            "Accept": "application/json",
        },
    )
    with urllib.request.urlopen(req, timeout=20) as r:
        return json.loads(r.read().decode())


def _path(user):
    safe = "".join(c for c in user.lower() if c.isalnum() or c in "-_") or "default"
    return os.path.join(DATA, "models", safe + ".joblib")


def _train_user(name, taste):
    feats = taste.get("feats", {})
    opened = set(taste.get("opened", {}))
    dismissed = set(taste.get("dismissed", {}))
    shown = taste.get("shown", {})
    ipos = set(taste.get("ipos", {}))
    ineg = set(taste.get("ineg", {}))
    rows, labels, weights = [], [], []
    for key, toks in feats.items():
        if key in opened:
            y, w = 1, 1.0
        elif key in dismissed:
            y, w = 0, 3.0
        elif key in ipos:
            y, w = 1, 0.7
        elif key in ineg:
            y, w = 0, 2.0
        elif shown.get(key, 0) >= 3:
            y, w = 0, 0.5
        else:
            continue
        rows.append({t: 1.0 for t in toks.split(" ") if t})
        labels.append(y)
        weights.append(w)
    info = {"samples": len(rows), "positives": sum(labels), "trained": False}
    if len(rows) >= 8 and 0 < sum(labels) < len(labels):
        vec = DictVectorizer()
        x = vec.fit_transform(rows)
        clf = LogisticRegression(C=0.7, max_iter=300, class_weight="balanced")
        clf.fit(x, labels, sample_weight=weights)
        joblib.dump((vec, clf), _path(name))
        _models[name.lower()] = (vec, clf)
        info["trained"] = True
    _status["users"][name] = info


def train_all():
    if not (JF_URL and JF_KEY):
        return
    for u in _jf("/Users"):
        try:
            dp = _jf(
                "/DisplayPreferences/bunoflix-taste?client=bunoflix&userId="
                + urllib.parse.quote(u["Id"])
            )
            raw = (dp.get("CustomPrefs") or {}).get("taste")
            if raw:
                _train_user(u["Name"], json.loads(raw))
        except Exception as e:  # one user failing must not stop the rest
            _status["users"][u.get("Name", "?")] = {"error": str(e)}
    _status["last_train"] = time.strftime("%Y-%m-%d %H:%M:%S")


def _loop():
    time.sleep(30)
    while True:
        try:
            train_all()
        except Exception as e:
            _status["error"] = str(e)
        time.sleep(RETRAIN_HOURS * 3600)


@app.on_event("startup")
def startup():
    threading.Thread(target=_loop, daemon=True).start()


def _model(user):
    key = user.lower()
    if key in _models:
        return _models[key]
    p = _path(user)
    if os.path.exists(p):
        _models[key] = joblib.load(p)
        return _models[key]
    return None


class Item(BaseModel):
    key: str
    tokens: list[str]


class ScoreReq(BaseModel):
    user: str = "default"
    items: list[Item]


@app.get("/health")
def health(authorization: str = Header(default="")):
    _auth(authorization)
    return {"ok": True, **_status}


@app.post("/train")
def train(authorization: str = Header(default="")):
    _auth(authorization)
    threading.Thread(target=train_all, daemon=True).start()
    return {"started": True}


@app.post("/score")
def score(req: ScoreReq, authorization: str = Header(default="")):
    _auth(authorization)
    m = _model(req.user)
    if m is None:
        return {"scores": {}, "model": False}
    vec, clf = m
    x = vec.transform([{t: 1.0 for t in i.tokens} for i in req.items])
    p = clf.predict_proba(x)[:, 1]
    return {"scores": {i.key: float(v) for i, v in zip(req.items, p)}, "model": True}

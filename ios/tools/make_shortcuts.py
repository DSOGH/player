#!/usr/bin/env python3
"""Writes the ready-made Siri shortcuts (unsigned .shortcut files) that Player offers to add.

Each one opens a dsoghplayer://do/... link, which Player acts on. They exist because iOS doesn't run
Player's own Siri actions on some sideloaded installs. CI signs them with `shortcuts sign` (macOS only),
since iOS refuses unsigned shortcut files.

usage: make_shortcuts.py OUT_DIR
"""
import os
import plistlib
import sys
import uuid

OBJ = "\ufffc"  # where a variable goes in a text field


def uid():
    return str(uuid.uuid4()).upper()


def out(action_uuid, name):
    return {"OutputUUID": action_uuid, "Type": "ActionOutput", "OutputName": name}


def text_with(before, var, after=""):
    """a text field: before + variable + after (ranges count UTF-16 units)"""
    pos = len(before.encode("utf-16-le")) // 2
    return {
        "Value": {"string": before + OBJ + after, "attachmentsByRange": {"{%d, 1}" % pos: var}},
        "WFSerializationType": "WFTextTokenString",
    }


def open_link(url_value):
    """the URL action, then Open URLs on it"""
    u = uid()
    return [
        {"WFWorkflowActionIdentifier": "is.workflow.actions.url",
         "WFWorkflowActionParameters": {"UUID": u, "WFURLActionURL": url_value}},
        {"WFWorkflowActionIdentifier": "is.workflow.actions.openurl",
         "WFWorkflowActionParameters": {
             "WFInput": {"Value": out(u, "URL"), "WFSerializationType": "WFTextTokenAttachment"},
             "Show-WFInput": True}},
    ]


def simple(path):
    return open_link("dsoghplayer://do/" + path)


def asking(prompt, path):
    """asks (Siri asks out loud), then opens the link with the answer after q="""
    a, e = uid(), uid()
    return [
        {"WFWorkflowActionIdentifier": "is.workflow.actions.ask",
         "WFWorkflowActionParameters": {"UUID": a, "WFAskActionPrompt": prompt, "WFInputType": "Text"}},
        {"WFWorkflowActionIdentifier": "is.workflow.actions.urlencode",
         "WFWorkflowActionParameters": {
             "UUID": e,
             "WFInput": {"Value": out(a, "Provided Input"), "WFSerializationType": "WFTextTokenAttachment"}}},
    ] + open_link(text_with("dsoghplayer://do/" + path + "?q=", out(e, "URL Encoded Text")))


# file name = the shortcut's name = what you say to Siri
SHORTCUTS = [
    ("DJ time", simple("dj")),
    ("Song request", asking("What should I play?", "song")),
    ("Play an artist", asking("Which artist?", "artist")),
    ("Queue a song", asking("What should I add to the queue?", "queue")),
    ("Player playlist", asking("Which playlist?", "playlist")),
    ("Player liked songs", simple("liked")),
    ("Shuffle Player", simple("shuffle")),
    ("Resume Player", simple("resume")),
    ("More like this", simple("radio")),
    ("Like this song", simple("like")),
    ("Add this to a playlist", asking("Which playlist?", "addto")),
    ("Player pause", simple("toggle")),
    ("Player skip", simple("next")),
    ("Player go back", simple("previous")),
    ("What's playing in Player", simple("whatsplaying")),
    ("Player sleep timer", asking("How many minutes?", "sleep")),
]


def workflow(actions):
    return {
        "WFWorkflowClientVersion": "2302.0.4",
        "WFWorkflowMinimumClientVersion": 900,
        "WFWorkflowMinimumClientVersionString": "900",
        "WFWorkflowIcon": {"WFWorkflowIconStartColor": 4282601983, "WFWorkflowIconGlyphNumber": 61440},
        "WFWorkflowImportQuestions": [],
        "WFWorkflowTypes": [],
        "WFWorkflowInputContentItemClasses": [],
        "WFWorkflowOutputContentItemClasses": [],
        "WFQuickActionSurfaces": [],
        "WFWorkflowHasShortcutInputVariables": False,
        "WFWorkflowHasOutputFallback": False,
        "WFWorkflowActions": actions,
    }


def main():
    d = sys.argv[1]
    os.makedirs(d, exist_ok=True)
    for name, actions in SHORTCUTS:
        with open(os.path.join(d, name + ".shortcut"), "wb") as f:
            plistlib.dump(workflow(actions), f, fmt=plistlib.FMT_BINARY)
        print("wrote", name)


if __name__ == "__main__":
    main()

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


# file name = the shortcut's name = what you say to Siri. No "play", "pause", "skip", "shuffle", "like" or "Player"
# in the names: Siri sends those to its own music commands (which can't reach a sideloaded app) instead of the shortcut.
SHORTCUTS = [
    ("DJ request", asking("What do you want to hear?", "say")),
    ("DJ time", simple("dj")),
    ("Song request", asking("What should I play?", "song")),
    ("Artist mix", asking("Which artist?", "artist")),
    ("Queue request", asking("What should I add to the queue?", "queue")),
    ("Playlist time", asking("Which playlist?", "playlist")),
    ("Liked songs mix", simple("liked")),
    ("Mix it all", simple("shuffle")),
    ("Back to my music", simple("resume")),
    ("Keep this vibe", simple("radio")),
    ("Save this song", simple("like")),
    ("Save to a playlist", asking("Which playlist?", "addto")),
    ("DJ break", simple("toggle")),
    ("Switch it up", simple("next")),
    ("Run it back", simple("previous")),
    ("Track check", simple("whatsplaying")),
    ("DJ sleep timer", asking("How many minutes?", "sleep")),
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

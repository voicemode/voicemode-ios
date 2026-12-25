# fm: VoiceMode's help is our own text, deltachat-ios/Assets/Help/en/help.html
# (scripts/fm/help-check.py checks it). This script would put Delta Chat's
# GPL help back in its place, so it stops here.
echo "create-local-help.sh: VoiceMode's help is its own; see scripts/fm/help-check.py" >&2
exit 1

rm deltachat-ios/Assets/Help/*.png
../deltachat-pages/tools/create-local-help.py ../deltachat-pages/result deltachat-ios/Assets/Help

rm -r deltachat-ios/Assets/Help/zh-Hant
mv deltachat-ios/Assets/Help/zh_CN deltachat-ios/Assets/Help/zh-Hant
cp scripts/local-help-image-replacements/*.png deltachat-ios/Assets/Help
echo "Done."


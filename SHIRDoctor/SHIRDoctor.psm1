foreach ($folder in 'Private','Public') {
    foreach ($source in Get-ChildItem "$PSScriptRoot/$folder" -Filter *.ps1 -File) {
        . $source.FullName
    }
}

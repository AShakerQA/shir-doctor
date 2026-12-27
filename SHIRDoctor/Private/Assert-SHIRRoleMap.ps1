$script:shirActivityRoles = [string[]]@('Delivery','Archive','Staging','Backup')

function Assert-SHIRRoleMap([hashtable]$ActivityRoles, [switch]$PassThru) {
    # Match the Action's duplicate-key check even if the caller used an ordinal map.
    $seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    # Use exact names for both qualified overrides and activity fallbacks.
    $map = [Collections.Generic.Dictionary[string,string]]::new([StringComparer]::Ordinal)
    foreach ($key in $ActivityRoles.psbase.Keys) {
        if (!(Test-SHIRAttributionLabel $key) -or !$seen.Add($key)) { throw 'Invalid activity role key.' }
        $role = $ActivityRoles[$key]
        if (!(Test-SHIRExactName $role $script:shirActivityRoles)) { throw 'Invalid activity role.' }
        $map.Add($key, $role)
    }
    if ($PassThru) { return $map }
}

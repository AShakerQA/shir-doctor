function Assert-SHIRRoleMap([hashtable]$ActivityRoles) {
    foreach ($role in $ActivityRoles.psbase.Values) {
        if ($role -isnot [string] -or $role -cnotin "Delivery", "Archive", "Staging", "Backup") { throw "Invalid activity role" }
    }
}

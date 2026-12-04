#!/usr/bin/python3
# Isolated fixture: never contacts Orca or modifies the user's workspaces.
import json, sys, time
if sys.argv[1] == 'status':
    time.sleep(8)
elif sys.argv[1:3] == ['environment', 'list']:
    if '--environment' in sys.argv:
        print(json.dumps({'ok':False, 'error':{'message':'environment list must not take --environment'}}))
    else:
        print(json.dumps({'ok':True, 'result':{'environments':[]}}))
else:
    print(json.dumps({'ok':True, 'result':{'payload':'x'*180000}}))

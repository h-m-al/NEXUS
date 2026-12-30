"""Operator opens one real Auth emulator action for a dedicated test address.
No production destinations, administrator privileges, browser links or persistent secrets.
"""
import getpass
from http.client import HTTPConnection, HTTPException
import json
import sys
import warnings

from native_proof import require, CheckFailed

ADDRESS = 'practice@example.test'
METHODS = {'verify':('VERIFY_EMAIL','update'), 'reset':('PASSWORD_RESET','resetPassword')}


def _request(method, path, payload=None):
    connection = HTTPConnection('127.0.0.1',9099,timeout=12)
    try:
        connection.request(method,path,body=json.dumps(payload) if payload else None,
                           headers={'Content-Type':'application/json'})
        response=connection.getresponse()
        require(response.status==200,'The local Auth emulator did not accept this action.')
        data=response.read(1024*1024+1)
        require(len(data)<=1024*1024,'Unexpected local Auth response.')
        return json.loads(data)
    except (HTTPException,OSError,ValueError):
        raise CheckFailed('The local Auth emulator could not complete this action.') from None
    finally:
        connection.close()


def apply_local_letter(services, action, replacement=None):
    require(action in METHODS and services.env.get('FIREBASE_AUTH_EMULATOR_HOST')=='127.0.0.1:9099',
            'Only available on the isolated Auth emulator.')
    services.healthy()
    if action=='reset':
        require(isinstance(replacement,str) and 8<=len(replacement)<=128,
                'Use 8–128 characters for the disposable password.')
    else:
        require(replacement is None,'Unexpected input for verification.')
    kind,method=METHODS[action]
    mailbox=_request('GET','/emulator/v1/projects/demo-nexus/oobCodes')
    require(isinstance(mailbox,dict) and isinstance(mailbox.get('oobCodes'),list),
            'Unreadable Auth emulator mailbox. No action was applied.')
    matching=[row for row in mailbox['oobCodes'] if isinstance(row,dict) and
              isinstance(row.get('email'),str) and row['email'].lower()==ADDRESS and row.get('requestType')==kind]
    require(len(matching)==1 and isinstance(matching[0].get('oobCode'),str) and matching[0]['oobCode'],
            'One matching local link is required. Request it once in the app for the practice address.')
    payload={'oobCode':matching[0]['oobCode']}
    if action=='reset':
        payload['newPassword']=replacement
    services.healthy()
    result=_request('POST','/identitytoolkit.googleapis.com/v1/accounts:'+method+'?key=demo-local',payload)
    require(isinstance(result,dict) and isinstance(result.get('email'),str) and result['email'].lower()==ADDRESS,'Check the practice account in the app before continuing.')


def open_letter(services, action):
    require(sys.stdin.isatty() and action in METHODS, 'Use a private terminal on this Mac.')
    print('Only the newly registered practice@example.test account in this temporary session is eligible.')
    print('Apply the local '+('password reset' if action=='reset' else 'verification')+' link?')
    if input('Type APPLY to continue or press Return to cancel > ').strip()!='APPLY':
        return False
    replacement=None
    if action=='reset':
        with warnings.catch_warnings():
            warnings.simplefilter('error',getpass.GetPassWarning)
            try:
                replacement=getpass.getpass('New disposable password, 8–128 characters. Never reuse a personal password > ')
                require(replacement==getpass.getpass('Repeat the new disposable password > '),'Passwords differ.')
            except getpass.GetPassWarning:
                raise CheckFailed('Hidden input unavailable. No password was read.') from None
    apply_local_letter(services,action,replacement)
    return True
